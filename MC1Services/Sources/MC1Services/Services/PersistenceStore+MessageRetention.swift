import Foundation
import SwiftData

private enum MessageRetentionStoreConstants {
  static let defaultBatchSize = 500
  static let variableChunkSize = 500
  static let survivingProbeLimit = 1
}

public extension PersistenceStore {
  static let defaultMessageRetentionBatchSize = MessageRetentionStoreConstants.defaultBatchSize

  func countMessagesOlderThan(_ cutoff: Date) throws -> Int {
    let cutoffDate = cutoff
    let messagePredicate = #Predicate<Message> {
      $0.createdAt < cutoffDate && $0.reactionTargetMessageID == nil
    }
    let roomPredicate = #Predicate<RoomMessage> {
      $0.createdAt < cutoffDate
    }
    let messageCount = try modelContext.fetchCount(FetchDescriptor(predicate: messagePredicate))
    let roomCount = try modelContext.fetchCount(FetchDescriptor(predicate: roomPredicate))
    return messageCount + roomCount
  }

  func pruneMessagesOlderThan(
    _ cutoff: Date,
    batchSize: Int = PersistenceStore.defaultMessageRetentionBatchSize,
    onBatchCommitted: (@Sendable (MessageRetentionPruneResult) -> Void)? = nil
  ) async throws -> MessageRetentionPruneResult {
    let effectiveBatchSize = max(1, batchSize)
    var accumulated = MessageRetentionPruneResult.empty

    while true {
      try Task.checkCancellation()
      let batchResult = try pruneMessagesBatch(cutoffDate: cutoff, batchSize: effectiveBatchSize)
      guard batchResult.hasRawDeletes else { break }

      let batchPruneResult = MessageRetentionPruneResult(
        deletedMessages: batchResult.deletedVisibleMessages,
        deletedRoomMessages: batchResult.deletedRoomMessages,
        deletedMessageIDs: batchResult.deletedMessageIDs,
        affectedConversationIDs: batchResult.affectedConversationIDs,
        affectedRoomSessionIDs: batchResult.affectedRoomSessionIDs
      )
      accumulated.formMerge(batchPruneResult)
      onBatchCommitted?(batchPruneResult)

      await Task.yield()
    }

    return accumulated
  }

  #if DEBUG
    func setPruneMessagesFaultInjection(_ hook: (@Sendable () throws -> Void)?) {
      pruneMessagesFaultInjection = hook
    }
  #endif
}

// MARK: - Batch Implementation

private extension PersistenceStore {
  struct RetentionBatchSummary {
    let hasRawDeletes: Bool
    let deletedVisibleMessages: Int
    let deletedRoomMessages: Int
    let deletedMessageIDs: Set<UUID>
    let affectedConversationIDs: Set<ChatConversationID>
    let affectedRoomSessionIDs: Set<UUID>

    static let empty = RetentionBatchSummary(
      hasRawDeletes: false,
      deletedVisibleMessages: 0,
      deletedRoomMessages: 0,
      deletedMessageIDs: [],
      affectedConversationIDs: [],
      affectedRoomSessionIDs: []
    )
  }

  func pruneMessagesBatch(cutoffDate: Date, batchSize: Int) throws -> RetentionBatchSummary {
    // Commit deferred writes before opening the batch transaction so a rollback
    // cannot discard unrelated buffered RXLog inserts.
    try commitDeferredWrites()

    do {
      var messageDescriptor = FetchDescriptor<Message>(
        predicate: #Predicate { $0.createdAt < cutoffDate }
      )
      messageDescriptor.fetchLimit = batchSize
      messageDescriptor.relationshipKeyPathsForPrefetching = [\.repeats]
      let expiredMessages = try modelContext.fetch(messageDescriptor)

      var roomDescriptor = FetchDescriptor<RoomMessage>(
        predicate: #Predicate { $0.createdAt < cutoffDate }
      )
      roomDescriptor.fetchLimit = batchSize
      let expiredRoomMessages = try modelContext.fetch(roomDescriptor)

      guard !expiredMessages.isEmpty || !expiredRoomMessages.isEmpty else {
        return .empty
      }

      let messagesToDelete = try expandWithTransitiveOutgoingReactions(expiredMessages)

      var deletedVisibleMessages = 0
      var deletedMessageIDs: Set<UUID> = []
      var affectedConversationIDs: Set<ChatConversationID> = []
      var affectedContactIDs: Set<UUID> = []
      var affectedChannelsByRadio: [UUID: Set<UInt8>] = [:]
      var affectedRoomSessionIDs: Set<UUID> = []

      for message in messagesToDelete {
        deletedMessageIDs.insert(message.id)
        if message.reactionTargetMessageID == nil {
          deletedVisibleMessages += 1
        }
        if let contactID = message.contactID {
          affectedContactIDs.insert(contactID)
          affectedConversationIDs.insert(.dm(radioID: message.radioID, contactID: contactID))
        }
        if let channelIndex = message.channelIndex {
          affectedChannelsByRadio[message.radioID, default: []].insert(channelIndex)
          affectedConversationIDs.insert(.channel(radioID: message.radioID, channelIndex: channelIndex))
        }
      }

      for roomMessage in expiredRoomMessages {
        deletedMessageIDs.insert(roomMessage.id)
        affectedRoomSessionIDs.insert(roomMessage.sessionID)
      }

      // Compute surviving counts before staging deletes so counter reconciliation
      // cannot depend on how SwiftData handles pending deletes in fetchCount.
      try reconcileAffectedConversationsBeforeDelete(
        cutoffDate: cutoffDate,
        affectedContactIDs: affectedContactIDs,
        affectedChannelsByRadio: affectedChannelsByRadio,
        affectedRoomSessionIDs: affectedRoomSessionIDs,
        deletedMessages: messagesToDelete,
        deletedRoomMessages: expiredRoomMessages
      )

      try _stageMessageCascadeDeletes(messagesToDelete)
      for roomMessage in expiredRoomMessages {
        modelContext.delete(roomMessage)
      }

      #if DEBUG
        try pruneMessagesFaultInjection?()
      #endif
      try modelContext.save()

      return RetentionBatchSummary(
        hasRawDeletes: true,
        deletedVisibleMessages: deletedVisibleMessages,
        deletedRoomMessages: expiredRoomMessages.count,
        deletedMessageIDs: deletedMessageIDs,
        affectedConversationIDs: affectedConversationIDs,
        affectedRoomSessionIDs: affectedRoomSessionIDs
      )
    } catch {
      modelContext.rollback()
      throw error
    }
  }

  /// Transitively gathers outgoing reaction wire `Message` rows whose target is in
  /// `seedMessages` using instance fetches so `rollback()` stays atomic.
  func expandWithTransitiveOutgoingReactions(_ seedMessages: [Message]) throws -> [Message] {
    guard !seedMessages.isEmpty else { return [] }
    var byID: [UUID: Message] = Dictionary(uniqueKeysWithValues: seedMessages.map { ($0.id, $0) })
    var frontierIDs = Array(byID.keys)

    while !frontierIDs.isEmpty {
      let fetchedReactions = try fetchInChunks(
        keys: frontierIDs,
        chunkSize: MessageRetentionStoreConstants.variableChunkSize
      ) { chunk in
        let predicate = #Predicate<Message> { message in
          if let targetID = message.reactionTargetMessageID {
            chunk.contains(targetID)
          } else {
            false
          }
        }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.relationshipKeyPathsForPrefetching = [\.repeats]
        return try modelContext.fetch(descriptor)
      }

      var nextFrontier: [UUID] = []
      for reaction in fetchedReactions where byID[reaction.id] == nil {
        byID[reaction.id] = reaction
        nextFrontier.append(reaction.id)
      }
      frontierIDs = nextFrontier
    }

    return Array(byID.values)
  }

  func reconcileAffectedConversationsBeforeDelete(
    cutoffDate: Date,
    affectedContactIDs: Set<UUID>,
    affectedChannelsByRadio: [UUID: Set<UInt8>],
    affectedRoomSessionIDs: Set<UUID>,
    deletedMessages: [Message],
    deletedRoomMessages: [RoomMessage]
  ) throws {
    try reconcileContactCounters(
      affectedContactIDs: affectedContactIDs,
      deletedMessages: deletedMessages
    )
    try reconcileChannelCounters(
      cutoffDate: cutoffDate,
      affectedChannelsByRadio: affectedChannelsByRadio,
      deletedMessages: deletedMessages
    )
    try reconcileRoomSessionCounters(
      affectedRoomSessionIDs: affectedRoomSessionIDs,
      deletedRoomMessages: deletedRoomMessages
    )
  }

  func reconcileContactCounters(
    affectedContactIDs: Set<UUID>,
    deletedMessages: [Message]
  ) throws {
    guard !affectedContactIDs.isEmpty else { return }
    let contacts = try fetchInChunks(
      keys: Array(affectedContactIDs),
      chunkSize: MessageRetentionStoreConstants.variableChunkSize
    ) { chunk in
      try modelContext.fetch(FetchDescriptor<Contact>(predicate: #Predicate { chunk.contains($0.id) }))
    }

    let incomingRaw = MessageDirection.incoming.rawValue
    for contact in contacts {
      guard contact.unreadCount > 0 || contact.unreadMentionCount > 0 else { continue }
      let targetID: UUID? = contact.id
      let deletedForContact = deletedMessages.filter {
        $0.contactID == contact.id && $0.reactionTargetMessageID == nil
      }

      let preVisible = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
        $0.contactID == targetID && $0.reactionTargetMessageID == nil
      }))
      let remainingVisible = max(0, preVisible - deletedForContact.count)

      let remainingIncoming: Int
      if contact.unreadCount > 0 {
        let deletedIncoming = deletedForContact.count(where: { $0.directionRawValue == incomingRaw })
        let preIncoming = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
          $0.contactID == targetID && $0.directionRawValue == incomingRaw && $0.reactionTargetMessageID == nil
        }))
        remainingIncoming = max(0, preIncoming - deletedIncoming)
      } else {
        remainingIncoming = 0
      }

      let remainingUnseenMentions: Int
      if contact.unreadMentionCount > 0 {
        let deletedUnseenMentions = deletedForContact.count(where: { $0.containsSelfMention && !$0.mentionSeen })
        let preUnseenMentions = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
          $0.contactID == targetID && $0.containsSelfMention == true && $0.mentionSeen == false && $0.reactionTargetMessageID == nil
        }))
        remainingUnseenMentions = max(0, preUnseenMentions - deletedUnseenMentions)
      } else {
        remainingUnseenMentions = 0
      }

      (contact.unreadCount, contact.unreadMentionCount) = clampedConversationCounters(
        currentUnread: contact.unreadCount,
        currentMentions: contact.unreadMentionCount,
        remainingVisible: remainingVisible,
        remainingIncoming: remainingIncoming,
        remainingUnseenMentions: remainingUnseenMentions
      )
    }
  }

  func reconcileChannelCounters(
    cutoffDate: Date,
    affectedChannelsByRadio: [UUID: Set<UInt8>],
    deletedMessages: [Message]
  ) throws {
    guard !affectedChannelsByRadio.isEmpty else { return }
    let channels = try fetchInChunks(
      keys: Array(affectedChannelsByRadio.keys),
      chunkSize: MessageRetentionStoreConstants.variableChunkSize
    ) { chunk in
      try modelContext.fetch(FetchDescriptor<Channel>(predicate: #Predicate { chunk.contains($0.radioID) }))
    }

    let incomingRaw = MessageDirection.incoming.rawValue
    for channel in channels {
      guard affectedChannelsByRadio[channel.radioID]?.contains(channel.index) == true else { continue }
      let hasUnread = channel.unreadCount > 0 || channel.unreadMentionCount > 0
      guard hasUnread || channel.lastMessageDate != nil else { continue }

      let targetRadioID = channel.radioID
      let targetChannelIndex: UInt8? = channel.index

      if !hasUnread {
        var survivingProbe = FetchDescriptor<Message>(predicate: #Predicate {
          $0.radioID == targetRadioID
            && $0.channelIndex == targetChannelIndex
            && $0.createdAt >= cutoffDate
            && $0.reactionTargetMessageID == nil
        })
        survivingProbe.fetchLimit = MessageRetentionStoreConstants.survivingProbeLimit
        if try !(modelContext.fetch(survivingProbe)).isEmpty {
          continue
        }
      }

      let deletedForChannel = deletedMessages.filter {
        $0.radioID == channel.radioID && $0.channelIndex == channel.index && $0.reactionTargetMessageID == nil
      }

      let preVisible = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
        $0.radioID == targetRadioID && $0.channelIndex == targetChannelIndex && $0.reactionTargetMessageID == nil
      }))
      let remainingVisible = max(0, preVisible - deletedForChannel.count)

      if remainingVisible == 0 {
        channel.lastMessageDate = nil
      }
      guard hasUnread else { continue }

      let remainingIncoming: Int
      if channel.unreadCount > 0 {
        let deletedIncoming = deletedForChannel.count(where: { $0.directionRawValue == incomingRaw })
        let preIncoming = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
          $0.radioID == targetRadioID
            && $0.channelIndex == targetChannelIndex
            && $0.directionRawValue == incomingRaw
            && $0.reactionTargetMessageID == nil
        }))
        remainingIncoming = max(0, preIncoming - deletedIncoming)
      } else {
        remainingIncoming = 0
      }

      let remainingUnseenMentions: Int
      if channel.unreadMentionCount > 0 {
        let deletedUnseenMentions = deletedForChannel.count(where: { $0.containsSelfMention && !$0.mentionSeen })
        let preUnseenMentions = try modelContext.fetchCount(FetchDescriptor<Message>(predicate: #Predicate {
          $0.radioID == targetRadioID
            && $0.channelIndex == targetChannelIndex
            && $0.containsSelfMention == true
            && $0.mentionSeen == false
            && $0.reactionTargetMessageID == nil
        }))
        remainingUnseenMentions = max(0, preUnseenMentions - deletedUnseenMentions)
      } else {
        remainingUnseenMentions = 0
      }

      (channel.unreadCount, channel.unreadMentionCount) = clampedConversationCounters(
        currentUnread: channel.unreadCount,
        currentMentions: channel.unreadMentionCount,
        remainingVisible: remainingVisible,
        remainingIncoming: remainingIncoming,
        remainingUnseenMentions: remainingUnseenMentions
      )
    }
  }

  func clampedConversationCounters(
    currentUnread: Int,
    currentMentions: Int,
    remainingVisible: Int,
    remainingIncoming: Int,
    remainingUnseenMentions: Int
  ) -> (unreadCount: Int, unreadMentionCount: Int) {
    guard remainingVisible > 0 else { return (0, 0) }
    let maxUnread = remainingIncoming == 0 ? 1 : remainingIncoming
    return (
      min(currentUnread, maxUnread),
      min(currentMentions, remainingUnseenMentions)
    )
  }

  func reconcileRoomSessionCounters(
    affectedRoomSessionIDs: Set<UUID>,
    deletedRoomMessages: [RoomMessage]
  ) throws {
    guard !affectedRoomSessionIDs.isEmpty else { return }
    let sessions = try fetchInChunks(
      keys: Array(affectedRoomSessionIDs),
      chunkSize: MessageRetentionStoreConstants.variableChunkSize
    ) { chunk in
      try modelContext.fetch(FetchDescriptor<RemoteNodeSession>(predicate: #Predicate { chunk.contains($0.id) }))
    }

    for session in sessions {
      guard session.unreadCount > 0 else { continue }
      let targetSessionID = session.id
      let deletedCount = deletedRoomMessages.count(where: { $0.sessionID == targetSessionID })
      let preCount = try modelContext.fetchCount(FetchDescriptor<RoomMessage>(predicate: #Predicate {
        $0.sessionID == targetSessionID
      }))
      let remaining = max(0, preCount - deletedCount)
      session.unreadCount = remaining == 0 ? 0 : min(session.unreadCount, remaining)
    }
  }
}
