import Foundation
import MeshCore
import os
import SwiftData

public extension PersistenceStore {
  // MARK: - Mention Tracking

  func markMentionSeen(messageID: UUID) throws {
    let targetID = messageID
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first else { return }
    message.mentionSeen = true
    try modelContext.save()
  }

  // MARK: - Message Operations

  /// Batch fetch last messages for multiple contacts in a single actor-isolated call.
  /// Runs N fetches with zero suspension points between them, avoiding N actor hops.
  func fetchLastMessages(contactIDs: [UUID], limit: Int) throws -> [UUID: [MessageDTO]] {
    var result: [UUID: [MessageDTO]] = [:]
    result.reserveCapacity(contactIDs.count)
    for contactID in contactIDs {
      result[contactID] = try fetchMessages(contactID: contactID, limit: limit)
    }
    return result
  }

  /// Batch fetch last messages for multiple channels in a single actor-isolated call.
  /// Runs N fetches with zero suspension points between them, avoiding N actor hops.
  func fetchLastChannelMessages(channels: [(radioID: UUID, channelIndex: UInt8, id: UUID)], limit: Int) throws -> [UUID: [MessageDTO]] {
    var result: [UUID: [MessageDTO]] = [:]
    result.reserveCapacity(channels.count)
    for channel in channels {
      result[channel.id] = try fetchMessages(radioID: channel.radioID, channelIndex: channel.channelIndex, limit: limit)
    }
    return result
  }

  /// Fetch messages for a contact
  func fetchMessages(contactID: UUID, limit: Int = 50, offset: Int = 0) throws -> [MessageDTO] {
    let targetContactID: UUID? = contactID
    let predicate = #Predicate<Message> { message in
      message.contactID == targetContactID
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: .reverse),
        SortDescriptor(\Message.timestamp, order: .reverse),
        SortDescriptor(\Message.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = limit
    descriptor.fetchOffset = offset

    let messages = try modelContext.fetch(descriptor)
    let dtos = messages.reversed().map { MessageDTO(from: $0) }
    return MessageDTO.reorderSameSenderClusters(dtos)
  }

  func newestUnreadIncomingMessage(contactID: UUID) async throws -> MessageDTO? {
    let targetContactID: UUID? = contactID
    let incoming = MessageDirection.incoming.rawValue
    let predicate = #Predicate<Message> { message in
      message.contactID == targetContactID
        && message.directionRawValue == incoming
        && !message.isRead
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: .reverse),
        SortDescriptor(\Message.timestamp, order: .reverse),
        SortDescriptor(\Message.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = 1
    guard let message = try modelContext.fetch(descriptor).first else { return nil }
    return MessageDTO(from: message)
  }

  /// Fetch messages for a channel
  func fetchMessages(radioID: UUID, channelIndex: UInt8, limit: Int = 50, offset: Int = 0) throws -> [MessageDTO] {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID && message.channelIndex == targetChannelIndex
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: .reverse),
        SortDescriptor(\Message.timestamp, order: .reverse),
        SortDescriptor(\Message.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = limit
    descriptor.fetchOffset = offset

    let messages = try modelContext.fetch(descriptor)
    let dtos = messages.reversed().map { MessageDTO(from: $0) }
    return MessageDTO.reorderSameSenderClusters(dtos)
  }

  /// Fetching one row beyond the limit distinguishes "exactly limit rows
  /// exist" from "more remain".
  private static let hasMoreProbeCount = 1

  /// Fetch the newest window for a contact: at least `floorLimit` rows,
  /// widened to every row with `sortDate` at or newer than `anchorSortDate`
  /// (nil means the floor alone). `hasMore` is whether older rows remain.
  ///
  /// A hidden reaction below the anchor falls out and shifts
  /// `totalFetchedCount` so the next `loadOlder` offset still points at it.
  func fetchMessageWindow(
    contactID: UUID,
    anchorSortDate: Date?,
    floorLimit: Int
  ) throws -> (messages: [MessageDTO], hasMore: Bool) {
    let targetContactID: UUID? = contactID
    let limit = try windowLimit(floorLimit: floorLimit, anchorSortDate: anchorSortDate) { anchor in
      #Predicate<Message> { message in
        message.contactID == targetContactID && message.sortDate >= anchor
      }
    }
    let predicate = #Predicate<Message> { message in
      message.contactID == targetContactID
    }
    return try fetchMessageWindow(predicate: predicate, limit: limit)
  }

  /// Fetch the newest window for a channel; see the contact variant.
  func fetchMessageWindow(
    radioID: UUID,
    channelIndex: UInt8,
    anchorSortDate: Date?,
    floorLimit: Int
  ) throws -> (messages: [MessageDTO], hasMore: Bool) {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    let limit = try windowLimit(floorLimit: floorLimit, anchorSortDate: anchorSortDate) { anchor in
      #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == targetChannelIndex
          && message.sortDate >= anchor
      }
    }
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID && message.channelIndex == targetChannelIndex
    }
    return try fetchMessageWindow(predicate: predicate, limit: limit)
  }

  private func windowLimit(
    floorLimit: Int,
    anchorSortDate: Date?,
    countPredicate: (Date) -> Predicate<Message>
  ) throws -> Int {
    guard let anchorSortDate else { return floorLimit }
    let count = try modelContext.fetchCount(
      FetchDescriptor(predicate: countPredicate(anchorSortDate))
    )
    return max(floorLimit, count)
  }

  private func fetchMessageWindow(
    predicate: Predicate<Message>,
    limit: Int
  ) throws -> (messages: [MessageDTO], hasMore: Bool) {
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: .reverse),
        SortDescriptor(\Message.timestamp, order: .reverse),
        SortDescriptor(\Message.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = limit + Self.hasMoreProbeCount

    var fetched = try modelContext.fetch(descriptor)
    let hasMore = fetched.count > limit
    if hasMore {
      fetched.removeLast()
    }
    let dtos = fetched.reversed().map { MessageDTO(from: $0) }
    return (MessageDTO.reorderSameSenderClusters(dtos), hasMore)
  }

  /// Finds the newest channel message matching a parsed reaction within `limit` candidates.
  func findChannelMessageForReaction(
    radioID: UUID,
    channelIndex: UInt8,
    parsedReaction: ParsedReaction,
    localNodeName: String?,
    limit: Int
  ) throws -> MessageDTO? {
    let logger = Logger(subsystem: "com.mc1", category: "PersistenceStore")
    logger.debug("[REACTION-MATCH] Looking for message: targetSender=\(parsedReaction.targetSender), hash=\(parsedReaction.messageHash), localNodeName=\(localNodeName ?? "nil")")
    let wanted = ChannelReactionTarget(senderName: parsedReaction.targetSender, messageHash: parsedReaction.messageHash)
    let isWanted = { (candidate: MessageDTO) in candidate.channelReactionTarget(localNodeName: localNodeName) == wanted }

    let candidates = try fetchChannelMessageCandidates(
      radioID: radioID,
      channelIndex: channelIndex,
      limit: limit
    )
    logger.debug("[REACTION-MATCH] Found \(candidates.count) candidates")
    if let match = candidates.first(where: isWanted) {
      logger.debug("[REACTION-MATCH] Found match!")
      return match
    }

    logger.debug("[REACTION-MATCH] No match found")
    return nil
  }

  /// Fetches newest channel message candidates for reaction matching without link-preview blobs.
  func fetchChannelMessageCandidates(
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) throws -> [MessageDTO] {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex

    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex
    }

    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = limit

    return try modelContext.fetch(descriptor).map { MessageDTO(from: $0, includeLinkPreviewBlobs: false) }
  }

  /// Fetches newest DM message candidates for reaction matching without link-preview blobs.
  func fetchDMMessageCandidates(
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) throws -> [MessageDTO] {
    let targetRadioID = radioID
    let targetContactID: UUID? = contactID

    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.contactID == targetContactID
    }

    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = limit

    return try modelContext.fetch(descriptor).map { MessageDTO(from: $0, includeLinkPreviewBlobs: false) }
  }

  /// Finds a DM message matching a reaction by hash.
  func findDMMessageForReaction(
    radioID: UUID,
    contactID: UUID,
    messageHash: String,
    limit: Int
  ) throws -> MessageDTO? {
    let logger = Logger(subsystem: "com.mc1", category: "PersistenceStore")
    logger.debug("[DM-REACTION-MATCH] Looking for DM: hash=\(messageHash), contactID=\(contactID)")

    let candidates = try fetchDMMessageCandidates(
      radioID: radioID,
      contactID: contactID,
      limit: limit
    )
    logger.debug("[DM-REACTION-MATCH] Found \(candidates.count) candidates")

    for candidate in candidates {
      // Skip messages that are themselves reactions
      if ReactionParser.isReactionText(candidate.text, isDM: true) {
        logger.debug("[DM-REACTION-MATCH] Skipping candidate (is reaction): \(candidate.text.prefix(30))")
        continue
      }

      let direction = candidate.direction == .outgoing ? "outgoing" : "incoming"
      let candidateHash = ReactionParser.generateMessageHash(
        text: candidate.text,
        timestamp: candidate.reactionTimestamp
      )
      logger.debug("[DM-REACTION-MATCH] Candidate: direction=\(direction), timestamp=\(candidate.timestamp), senderTimestamp=\(candidate.senderTimestamp ?? 0), hash=\(candidateHash), text=\(candidate.text.prefix(30))")
      if candidateHash == messageHash {
        logger.debug("[DM-REACTION-MATCH] Found match: \(candidate.id)")
        return candidate
      } else {
        logger.debug("[DM-REACTION-MATCH] Hash mismatch: \(candidateHash) != \(messageHash)")
      }
    }

    return nil
  }

  /// Fetch a message by ID
  func fetchMessage(id: UUID) throws -> MessageDTO? {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first.map { MessageDTO(from: $0) }
  }

  /// Check if a message with this deduplication key already exists for the given radio.
  func isDuplicateMessage(deduplicationKey: String, radioID: UUID) throws -> Bool {
    let targetKey = deduplicationKey
    let targetRadioID = radioID
    let predicate = #Predicate<Message> {
      $0.deduplicationKey == targetKey && $0.radioID == targetRadioID
    }
    return try modelContext.fetchCount(FetchDescriptor(predicate: predicate)) > 0
  }

  /// Fetch the message with this deduplication key for the given radio, if any.
  func fetchMessage(deduplicationKey: String, radioID: UUID) throws -> MessageDTO? {
    let targetKey = deduplicationKey
    let targetRadioID = radioID
    let predicate = #Predicate<Message> {
      $0.deduplicationKey == targetKey && $0.radioID == targetRadioID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first.map { MessageDTO(from: $0) }
  }

  /// Save a new message
  func saveMessage(_ dto: MessageDTO) throws {
    modelContext.insert(Message(dto: dto))
    try modelContext.save()
  }

  func saveReceivedChannelMessage(_ dto: MessageDTO, scope: ReceiveScope, conversationID: UUID?) async throws -> Bool {
    guard scope.isCurrent, scope.radioID == dto.radioID else { return false }
    if let conversationID, let index = dto.channelIndex,
       try fetchChannel(radioID: dto.radioID, index: index)?.textRulesID != conversationID {
      return false
    }
    try saveMessage(dto)
    return true
  }

  /// Update message status
  func updateMessageStatus(id: UUID, status: MessageStatus) throws {
    try commitDeferredWrites()
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first {
      if status == .failed, message.status != .failed {
        message.failureSeen = false
      }
      message.status = status
      do {
        _ = try stageOutgoingReaction(message)
        #if DEBUG
          try updateMessageStatusFaultInjection?(id, status)
        #endif
        try modelContext.save()
      } catch {
        modelContext.rollback()
        throw error
      }
    }
  }

  /// Update message status unless delivery has already won the race.
  ///
  /// - Returns: `true` if the row's status was changed, `false` if no row was
  ///   updated (either the row is already `.delivered`, or no row exists for
  ///   the given `id`). Callers must gate failure side effects (e.g., the
  ///   `MessageStatusEvent.failed` broadcast, UI toasts) on the return value
  ///   so they do not surface a `.failed` event for a delivered or absent row.
  func updateMessageStatusUnlessDelivered(id: UUID, status: MessageStatus) throws -> Bool {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first, message.status != .delivered else {
      return false
    }
    if status == .failed, message.status != .failed {
      message.failureSeen = false
    }
    message.status = status
    do {
      _ = try stageOutgoingReaction(message)
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    return true
  }

  /// Clears a retry-loop status (`.retrying`/`.pending`) back to `.sent` when
  /// the app-layer retry budget is spent but the end-to-end ACK may still
  /// arrive within `ackGiveUpWindow`.
  ///
  /// Terminal-safe: no-ops and returns `false` on a `.delivered` or `.failed`
  /// row, so it can never resurrect a row the expiry checker already failed or
  /// downgrade a delivered row. Returns `true` when the row moved to `.sent`.
  func clearRetryingToSent(id: UUID) throws -> Bool {
    try commitDeferredWrites()
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first,
          message.status != .delivered,
          message.status != .failed else {
      return false
    }
    message.status = .sent
    do {
      _ = try stageOutgoingReaction(message)
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    return true
  }

  /// Update message status with retry attempt information.
  ///
  /// Skips the write on a terminal row (`.delivered` or `.failed`) so a stale
  /// retry iteration cannot clobber a winning ACK, nor resurrect a row the
  /// expiry checker already failed in the loop's `waitForEvent` await-gap.
  /// This matches the terminal-safety of `clearRetryingToSent` and
  /// `updateMessageAck`.
  func updateMessageRetryStatus(
    id: UUID,
    status: MessageStatus,
    retryAttempt: Int,
    maxRetryAttempts: Int
  ) throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first,
       message.status != .delivered,
       message.status != .failed {
      message.status = status
      message.retryAttempt = retryAttempt
      message.maxRetryAttempts = maxRetryAttempts
      try modelContext.save()
    }
  }

  func updateMessageText(id: UUID, text: String) async throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    if let message = try modelContext.fetch(descriptor).first {
      message.text = text
      try modelContext.save()
    }
  }

  /// Update message timestamp (for resending)
  func updateMessageTimestamp(id: UUID, timestamp: UInt32) throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first {
      message.timestamp = timestamp
      try modelContext.save()
    }
  }

  func commitOutgoingDirectMessageTimestamp(id: UUID, timestamp: UInt32) async throws -> UInt32? {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    guard let message = try modelContext.fetch(descriptor).first else { return nil }
    let replacedTimestamp = message.status == .delivered ? message.timestamp : nil
    message.timestamp = timestamp
    if replacedTimestamp != nil {
      message.status = .pending
    }
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    return replacedTimestamp
  }

  func restoreUnacceptedDeliveredDirectMessage(id: UUID, timestamp: UInt32) async throws -> Bool {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    guard let message = try modelContext.fetch(descriptor).first else { return false }
    if message.status == .delivered { return true }
    guard message.status == .pending else { return false }
    message.timestamp = timestamp
    message.status = .delivered
    // The queued bump is undone with the timestamp, so the next drain commits this send again.
    let scopedMessageID = id
    let queuedPredicate = #Predicate<PendingSend> { row in
      row.messageID == scopedMessageID && row.ackDeadline == nil
    }
    if let row = try modelContext.fetch(FetchDescriptor(predicate: queuedPredicate)).first {
      row.attemptCount = Self.initialAttemptCount
    }
    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    return true
  }

  /// Update message ACK info.
  ///
  /// Both `.delivered` and `.failed` are terminal for this write: once the
  /// listener (or `finalizeSend`) writes `.delivered` + `roundTripTime`, a
  /// later `.sent` write from the send-return path is skipped so the
  /// authoritative delivery state is preserved; and once the expiry checker
  /// writes `.failed`, a late ACK landing in the checker's await-gap cannot
  /// flip the row to `.delivered`. The only late transition this write allows
  /// is the legitimate `.sent` -> `.delivered` upgrade.
  func updateMessageAck(id: UUID, ackCode: UInt32, status: MessageStatus, roundTripTime: UInt32? = nil) throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first {
      if message.status == .delivered || message.status == .failed, status != message.status { return }
      message.ackCode = ackCode
      message.status = status
      message.roundTripTime = roundTripTime
      do {
        _ = try stageOutgoingReaction(message)
        try modelContext.save()
      } catch {
        modelContext.rollback()
        throw error
      }
    }
  }

  /// Read-only diagnostic: whether an outgoing DM row persists `.sent` with
  /// this `ackCode`.
  func hasOutgoingSentDM(ackCode: UInt32) throws -> Bool {
    let target: UInt32? = ackCode
    let sentRaw = MessageStatus.sent.rawValue
    let outgoingRaw = MessageDirection.outgoing.rawValue
    let predicate = #Predicate<Message> { message in
      message.ackCode == target &&
        message.statusRawValue == sentRaw &&
        message.directionRawValue == outgoingRaw &&
        message.channelIndex == nil
    }
    return try modelContext.fetchCount(FetchDescriptor(predicate: predicate)) > 0
  }

  /// Mark a message as read
  func markMessageAsRead(id: UUID) throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first {
      message.isRead = true
      try modelContext.save()
    }
  }

  func prepareChannelMessageResend(id: UUID, timestamp: UInt32) throws {
    try commitDeferredWrites()
    guard let message = try fetchMessageModel(id: id) else {
      throw PersistenceStoreError.messageNotFound
    }
    let targetMessageID = id
    let predicate = #Predicate<MessageRepeat> { $0.messageID == targetMessageID }
    do {
      for repeat_ in try modelContext.fetch(FetchDescriptor(predicate: predicate)) {
        modelContext.delete(repeat_)
      }
      message.timestamp = timestamp
      message.heardRepeats = 0
      #if DEBUG
        try prepareChannelMessageResendSaveFaultInjection?()
      #endif
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
  }

  /// Update link preview data for a message
  func updateMessageLinkPreview(
    id: UUID,
    url: String?,
    title: String?,
    imageData: Data?,
    iconData: Data?,
    fetched: Bool
  ) throws {
    let targetID = id
    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    if let message = try modelContext.fetch(descriptor).first {
      message.linkPreviewURL = url
      message.linkPreviewTitle = title
      message.linkPreviewImageData = imageData
      message.linkPreviewIconData = iconData
      message.linkPreviewFetched = fetched
      try modelContext.save()
    }
  }

  /// Delete a message and its reactions
  func deleteMessage(id: UUID) throws {
    _ = try deleteMessageReturningCount(id: id)
  }

  /// Reports all removed message rows so callers can refresh a changed reaction chain.
  func deleteMessageAndCount(id: UUID) async throws -> Int {
    try deleteMessageReturningCount(id: id)
  }

  private func deleteMessageReturningCount(id: UUID) throws -> Int {
    let targetID = id
    var deletedMessageCount = try deleteOutgoingReactionsWithoutSaving(targetMessageIDs: [id])

    // Cascade PendingSend outside the `if let message` guard. An orphan
    // PendingSend (no matching Message row) can exist via several paths:
    // the queue's success-path `deletePendingSends` racing a deleteMessage
    // from another path; same-millisecond user delete + queue upsert;
    // historical bugs; tests. Reaping the PendingSend unconditionally on
    // deleteMessage is strictly stronger than gating on the Message
    // existing — there is no Message left to be "consistent" with, and
    // orphan PendingSends otherwise survive until the next purge cycle.
    let pendingPredicate = #Predicate<PendingSend> { row in
      row.messageID == targetID
    }
    for row in try modelContext.fetch(FetchDescriptor(predicate: pendingPredicate)) {
      modelContext.delete(row)
    }

    let predicate = #Predicate<Message> { message in
      message.id == targetID
    }
    if let message = try modelContext.fetch(FetchDescriptor(predicate: predicate)).first {
      // Inlined Reaction cascade — only meaningful when the Message
      // exists. Reactions are anchored to the Message row, so an
      // orphan-Message reaction is its own cleanup problem.
      try modelContext.delete(model: Reaction.self, where: #Predicate<Reaction> { reaction in
        reaction.messageID == targetID
      })
      modelContext.delete(message)
      deletedMessageCount += 1
    }
    try modelContext.save()
    return deletedMessageCount
  }

  /// Delete all channel messages from a specific sender for a device.
  /// Only deletes messages with a non-nil channelIndex (channel messages), preserving DMs.
  /// Cascades PendingSend, MessageRepeat, and Reaction rows associated with the deleted
  /// messages within a single save.
  func deleteChannelMessages(fromSender senderName: String, radioID: UUID) throws {
    let targetRadioID = radioID
    let targetSenderName: String? = senderName
    let messagePredicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.senderNodeName == targetSenderName &&
        message.channelIndex != nil
    }

    let messageIDs = try modelContext.fetch(FetchDescriptor(predicate: messagePredicate)).map(\.id)

    if !messageIDs.isEmpty {
      try deleteOutgoingReactionsWithoutSaving(targetMessageIDs: messageIDs)
      try _deletePendingSendsForMessageIDsWithoutSaving(messageIDs: messageIDs)
      // Cascade MessageRepeat alongside Reaction. Bulk `delete(model:where:)`
      // bypasses the `@Relationship(deleteRule: .cascade)` declared on
      // `Message → MessageRepeat`, so the cascade has to be explicit.
      // Chunk both predicates to stay under SQLITE_MAX_VARIABLE_NUMBER
      // (32766 on iOS 18+).
      let chunkSize = 500
      for start in stride(from: 0, to: messageIDs.count, by: chunkSize) {
        let chunk = Array(messageIDs[start..<min(start + chunkSize, messageIDs.count)])
        try modelContext.delete(model: Reaction.self, where: #Predicate {
          chunk.contains($0.messageID)
        })
        try modelContext.delete(model: MessageRepeat.self, where: #Predicate {
          chunk.contains($0.messageID)
        })
      }
    }

    try modelContext.delete(model: Message.self, where: messagePredicate)
    try modelContext.save()
  }

  /// Count pending messages for a device
  func countPendingMessages(radioID: UUID) throws -> Int {
    let targetRadioID = radioID
    let pendingStatus = MessageStatus.pending.rawValue
    let sendingStatus = MessageStatus.sending.rawValue
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        (message.statusRawValue == pendingStatus ||
          message.statusRawValue == sendingStatus)
    }
    return try modelContext.fetchCount(FetchDescriptor(predicate: predicate))
  }

  // MARK: - Heard Repeats

  /// Fetches outgoing channel messages in `timestamp` window and incoming channel messages in
  /// `createdAt` window so skewed sender clocks still correlate against local RX receive times.
  func fetchChannelMessagesForDatagramCorrelation(
    radioID: UUID,
    channelIndex: UInt8,
    around date: Date
  ) async throws -> [MessageDTO] {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    let outgoingRaw = MessageDirection.outgoing.rawValue
    let timestampRange = ChannelAppDataEnvelope.datagramMatchWindow(around: date)
    let lowerTimestamp = timestampRange.lowerBound
    let upperTimestamp = timestampRange.upperBound
    let outgoingPredicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex &&
        message.directionRawValue == outgoingRaw &&
        message.timestamp >= lowerTimestamp &&
        message.timestamp <= upperTimestamp
    }

    let incomingRaw = MessageDirection.incoming.rawValue
    let receiveRange = ChannelAppDataEnvelope.datagramReceiveWindow(around: date)
    let lowerDate = receiveRange.lowerBound
    let upperDate = receiveRange.upperBound
    let incomingPredicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex &&
        message.directionRawValue == incomingRaw &&
        message.createdAt >= lowerDate &&
        message.createdAt <= upperDate
    }

    var seenIDs: Set<UUID> = []
    var results: [MessageDTO] = []
    for model in try modelContext.fetch(FetchDescriptor(predicate: outgoingPredicate)) {
      if seenIDs.insert(model.id).inserted {
        results.append(MessageDTO(from: model, includeLinkPreviewBlobs: false))
      }
    }
    for model in try modelContext.fetch(FetchDescriptor(predicate: incomingPredicate)) {
      if seenIDs.insert(model.id).inserted {
        results.append(MessageDTO(from: model, includeLinkPreviewBlobs: false))
      }
    }
    return results
  }

  /// Fetches incoming clockless datagrams (`senderTimestamp == 0`) and timed incoming MeshSeq
  /// datagrams indexed by `deduplicationKey` prefix without scanning non-datagram text rows.
  func fetchIncomingDatagramMessages(radioID: UUID, channelIndex: UInt8) throws -> [MessageDTO] {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    let incomingRaw = MessageDirection.incoming.rawValue
    let zeroTimestamp: UInt32? = 0
    let zeroPredicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex &&
        message.directionRawValue == incomingRaw &&
        message.senderTimestamp == zeroTimestamp
    }
    let meshSeqKeyPrefix = "\(DeduplicationKey.channelPrefix)\(channelIndex)-\(DeduplicationKey.channelMeshSeqMarker)-"
    let seqPredicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex &&
        message.directionRawValue == incomingRaw &&
        (message.deduplicationKey?.starts(with: meshSeqKeyPrefix) ?? false)
    }

    var seenIDs: Set<UUID> = []
    var results: [MessageDTO] = []
    for model in try modelContext.fetch(FetchDescriptor(predicate: zeroPredicate)) {
      if seenIDs.insert(model.id).inserted {
        results.append(MessageDTO(from: model, includeLinkPreviewBlobs: false))
      }
    }
    for model in try modelContext.fetch(FetchDescriptor(predicate: seqPredicate)) {
      guard seenIDs.insert(model.id).inserted else { continue }
      let dto = MessageDTO(from: model, includeLinkPreviewBlobs: false)
      if dto.isDatagramMeshSeq {
        results.append(dto)
      }
    }
    return results
  }

  func updateMessageRegion(
    id: UUID,
    regionScope: String?,
    regionScopeMatches: [String]
  ) async throws {
    guard let message = try fetchMessageModel(id: id) else { return }
    message.applyReprocessedFloodRegion(
      regionScope: regionScope,
      regionScopeMatches: regionScopeMatches
    )
    try modelContext.save()
  }

  func fetchRecentSentChannelMessageKeys(radioID: UUID, limit: Int) async throws -> [SentChannelMessageKey]? {
    let targetRadioID = radioID
    let outgoingDirection = MessageDirection.outgoing.rawValue
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.channelIndex != nil
        && message.directionRawValue == outgoingDirection
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = limit
    let messages = try modelContext.fetch(descriptor)
    return messages.compactMap { message in
      message.channelIndex.map { SentChannelMessageKey(channelIndex: $0, timestamp: message.timestamp) }
    }
  }

  func fetchRecentIncomingChannelDeduplicationKeys(radioID: UUID, limit: Int) async throws -> [String]? {
    let targetRadioID = radioID
    let incomingDirection = MessageDirection.incoming.rawValue
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.channelIndex != nil
        && message.directionRawValue == incomingDirection
        && message.deduplicationKey != nil
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = limit
    return try modelContext.fetch(descriptor).compactMap(\.deduplicationKey)
  }

  /// Finds the outgoing channel message a heard repeat echoes back. The sender
  /// embeds a timestamp the channel payload authenticates and every mesh hop
  /// forwards byte-identical, so exact channel, timestamp, and text on the sending
  /// radio uniquely identify the original send; `HeardRepeatsService` deduplicates
  /// repeated echoes by RX-log-entry id.
  ///
  /// - Parameters:
  ///   - radioID: The radio that sent the message
  ///   - channelIndex: Channel the message was sent on
  ///   - timestamp: Sender timestamp from the message
  ///   - text: Message text to match
  /// - Returns: MessageDTO if found, nil otherwise
  func findSentChannelMessage(
    radioID: UUID,
    channelIndex: UInt8,
    timestamp: UInt32,
    text: String
  ) throws -> MessageDTO? {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    let targetTimestamp = timestamp
    let outgoingDirection = MessageDirection.outgoing.rawValue
    let targetText = text

    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.channelIndex == targetChannelIndex &&
        message.timestamp == targetTimestamp &&
        message.directionRawValue == outgoingDirection &&
        message.text == targetText
    }

    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first else {
      return nil
    }

    return MessageDTO(from: message)
  }

  /// Newest outgoing DM awaiting delivery to a contact whose key starts with `recipientHash`.
  /// Contact hashes are one byte, so collisions are possible; the newest active message wins.
  func findActiveOutgoingDM(radioID: UUID, recipientHash: UInt8) throws -> MessageDTO? {
    let contactIDs = Set(try fetchContacts(radioID: radioID)
      .filter { $0.publicKey.first == recipientHash }
      .map(\.id))
    guard !contactIDs.isEmpty else { return nil }

    let targetRadioID = radioID
    let outgoingDirection = MessageDirection.outgoing.rawValue
    let activeStatuses: Set<Int> = [
      MessageStatus.pending.rawValue,
      MessageStatus.sending.rawValue,
      MessageStatus.sent.rawValue,
      MessageStatus.retrying.rawValue,
    ]
    let predicate = #Predicate<Message> { message in
      message.radioID == targetRadioID &&
        message.directionRawValue == outgoingDirection &&
        message.contactID != nil
    }
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\Message.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = 200

    let candidates = try modelContext.fetch(descriptor)
    for message in candidates {
      guard activeStatuses.contains(message.statusRawValue),
            let contactID = message.contactID,
            contactIDs.contains(contactID) else { continue }
      return MessageDTO(from: message)
    }
    return nil
  }

  /// Saves a new MessageRepeat entry and links it to the parent message.
  func saveMessageRepeat(_ dto: MessageRepeatDTO) throws {
    // Fetch the parent message for relationship
    let targetMessageID = dto.messageID
    let messagePredicate = #Predicate<Message> { message in
      message.id == targetMessageID
    }
    var messageDescriptor = FetchDescriptor(predicate: messagePredicate)
    messageDescriptor.fetchLimit = 1

    guard let parentMessage = try modelContext.fetch(messageDescriptor).first else {
      throw PersistenceStoreError.messageNotFound
    }

    modelContext.insert(MessageRepeat(dto: dto, message: parentMessage))
    try modelContext.save()
  }

  /// Fetches all repeats for a given message, sorted by receivedAt ascending.
  func fetchMessageRepeats(messageID: UUID) throws -> [MessageRepeatDTO] {
    let targetMessageID = messageID
    let predicate = #Predicate<MessageRepeat> { repeat_ in
      repeat_.messageID == targetMessageID
    }
    let descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [SortDescriptor(\MessageRepeat.receivedAt, order: .forward)]
    )

    let results = try modelContext.fetch(descriptor)
    return results.map { MessageRepeatDTO(from: $0) }
  }

  /// Checks if a repeat already exists for the given RX log entry.
  func messageRepeatExists(rxLogEntryID: UUID) throws -> Bool {
    let targetID: UUID? = rxLogEntryID
    let predicate = #Predicate<MessageRepeat> { repeat_ in
      repeat_.rxLogEntryID == targetID
    }
    return try modelContext.fetchCount(FetchDescriptor(predicate: predicate)) > 0
  }

  /// Increments the heardRepeats count for a message and returns the new count.
  func incrementMessageHeardRepeats(id: UUID) throws -> Int {
    let targetID = id
    let predicate = #Predicate<Message> { message in message.id == targetID }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first else {
      return 0
    }

    message.heardRepeats += 1
    try modelContext.save()
    return message.heardRepeats
  }

  func admitIncomingPath(
    messageID: UUID,
    pathNodes: Data,
    pathLength: UInt8,
    snr: Double?,
    rssi: Int?,
    receivedAt: Date,
    rxLogEntryID: UUID?,
    canonicalContext: IncomingCanonicalContext? = nil
  ) throws -> IncomingPathAdmission {
    guard let message = try fetchMessageModel(id: messageID) else { return .missingParent }
    if message.pathNodes == nil {
      message.pathNodes = pathNodes
      message.pathLength = pathLength
      if message.rssi == nil {
        message.rssi = rssi
      }
      if let canonicalContext {
        if message.routeType == nil, let routeType = canonicalContext.routeType {
          message.routeType = routeType
        }
        if message.regionScope == nil, message.regionScopeMatches.isEmpty,
           canonicalContext.regionScope != nil || !canonicalContext.regionScopeMatches.isEmpty {
          message.regionScope = canonicalContext.regionScope
          message.regionScopeMatches = canonicalContext.regionScopeMatches
        }
      }
      try modelContext.save()
      return .adoptedCanonical
    }
    if message.pathNodes == pathNodes {
      if message.rssi == nil, let rssi {
        message.rssi = rssi
        try modelContext.save()
      }
      return .unchanged
    }
    if let rxLogEntryID, try messageRepeatExists(rxLogEntryID: rxLogEntryID) {
      return .unchanged
    }
    let existing = try fetchMessageRepeats(messageID: messageID)
    if existing.contains(where: { $0.pathNodes == pathNodes }) {
      return .unchanged
    }
    let repeatDTO = MessageRepeatDTO(
      messageID: messageID,
      receivedAt: receivedAt,
      pathNodes: pathNodes,
      pathLength: pathLength,
      snr: snr,
      rssi: rssi,
      rxLogEntryID: rxLogEntryID
    )
    modelContext.insert(MessageRepeat(dto: repeatDTO, message: message))
    message.heardRepeats += 1
    try modelContext.save()
    return .recordedExtra(message.heardRepeats)
  }

  func admitSentEcho(
    messageID: UUID,
    expectedTimestamp: UInt32,
    receivedAt: Date,
    pathNodes: Data,
    pathLength: UInt8,
    snr: Double?,
    rssi: Int?,
    rxLogEntryID: UUID?
  ) throws -> Int? {
    guard let message = try fetchMessageModel(id: messageID) else {
      throw PersistenceStoreError.messageNotFound
    }
    guard message.timestamp == expectedTimestamp else { return nil }
    if let rxLogEntryID, try messageRepeatExists(rxLogEntryID: rxLogEntryID) {
      return nil
    }
    let repeatDTO = MessageRepeatDTO(
      messageID: messageID,
      receivedAt: receivedAt,
      pathNodes: pathNodes,
      pathLength: pathLength,
      snr: snr,
      rssi: rssi,
      rxLogEntryID: rxLogEntryID
    )
    modelContext.insert(MessageRepeat(dto: repeatDTO, message: message))
    message.heardRepeats += 1
    try modelContext.save()
    return message.heardRepeats
  }

  private func fetchMessageModel(id: UUID) throws -> Message? {
    let targetID = id
    var descriptor = FetchDescriptor<Message>(predicate: #Predicate { $0.id == targetID })
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first
  }

  /// Writes `pathNodes` and `pathLength` only when the column is still nil.
  func adoptIncomingPathIfUnknown(id: UUID, pathNodes: Data, pathLength: UInt8) throws -> Bool {
    let targetID = id
    let predicate = #Predicate<Message> { message in message.id == targetID }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    guard let message = try modelContext.fetch(descriptor).first else { return false }
    if message.pathNodes != nil { return false }
    message.pathNodes = pathNodes
    message.pathLength = pathLength
    try modelContext.save()
    return true
  }

  /// Increments the sendCount for a message and returns the new count.
  func incrementMessageSendCount(id: UUID) throws -> Int {
    let targetID = id
    let predicate = #Predicate<Message> { message in message.id == targetID }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first else {
      return 0
    }

    message.sendCount += 1
    try modelContext.save()
    return message.sendCount
  }

  // MARK: - Reactions

  func admitReaction(_ dto: ReactionDTO) throws -> ReactionAdmission? {
    try commitDeferredWrites()
    do {
      guard let admission = try admitReactionWithoutSaving(dto) else { return nil }
      try modelContext.save()
      return admission
    } catch {
      modelContext.rollback()
      throw error
    }
  }

  internal func admitReactionWithoutSaving(_ dto: ReactionDTO) throws -> ReactionAdmission? {
    let messageID = dto.messageID
    let messagePredicate = #Predicate<Message> { $0.id == messageID }
    var messageDescriptor = FetchDescriptor(predicate: messagePredicate)
    messageDescriptor.fetchLimit = 1
    guard let message = try modelContext.fetch(messageDescriptor).first else { return nil }

    let senderName = dto.senderName
    let emoji = dto.emoji
    let existsPredicate = #Predicate<Reaction> {
      $0.messageID == messageID && $0.senderName == senderName && $0.emoji == emoji
    }
    let inserted = try modelContext.fetchCount(FetchDescriptor(predicate: existsPredicate)) == 0
    if inserted {
      modelContext.insert(Reaction(dto: dto))
    }
    let reactions = try fetchReactions(for: messageID, limit: ReactionParser.summaryRowLimit)
    let summary = ReactionParser.buildSummary(from: reactions)
    message.reactionSummary = summary
    return ReactionAdmission(messageID: messageID, summary: summary, inserted: inserted)
  }

  #if DEBUG
    func setUpdateMessageStatusFaultInjection(_ hook: (@Sendable (UUID, MessageStatus) throws -> Void)?) {
      updateMessageStatusFaultInjection = hook
    }
  #endif

  /// Saves a new reaction
  func saveReaction(_ dto: ReactionDTO) throws {
    let reaction = Reaction(
      id: dto.id,
      messageID: dto.messageID,
      emoji: dto.emoji,
      senderName: dto.senderName,
      messageHash: dto.messageHash,
      rawText: dto.rawText,
      receivedAt: dto.receivedAt,
      channelIndex: dto.channelIndex,
      contactID: dto.contactID,
      radioID: dto.radioID
    )
    modelContext.insert(reaction)
    try modelContext.save()
  }

  /// Fetches reactions for a message
  func fetchReactions(for messageID: UUID, limit: Int = 100) throws -> [ReactionDTO] {
    let targetMessageID = messageID
    var descriptor = FetchDescriptor<Reaction>(
      predicate: #Predicate { $0.messageID == targetMessageID },
      sortBy: [SortDescriptor(\Reaction.receivedAt, order: .reverse)]
    )
    descriptor.fetchLimit = limit
    return try modelContext.fetch(descriptor).map { ReactionDTO(from: $0) }
  }

  /// Checks if a reaction already exists (deduplication)
  func reactionExists(messageID: UUID, senderName: String, emoji: String) throws -> Bool {
    let targetMessageID = messageID
    let targetSenderName = senderName
    let targetEmoji = emoji
    let predicate = #Predicate<Reaction> {
      $0.messageID == targetMessageID &&
        $0.senderName == targetSenderName &&
        $0.emoji == targetEmoji
    }
    return try modelContext.fetchCount(FetchDescriptor(predicate: predicate)) > 0
  }

  /// Updates a message's reaction summary cache
  func updateMessageReactionSummary(messageID: UUID, summary: String?) throws {
    let targetMessageID = messageID
    let predicate = #Predicate<Message> { $0.id == targetMessageID }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1

    guard let message = try modelContext.fetch(descriptor).first else { return }
    message.reactionSummary = summary
    try modelContext.save()
  }

  /// Deletes all reactions for a message
  func deleteReactionsForMessage(messageID: UUID) throws {
    let targetMessageID = messageID
    try modelContext.delete(model: Reaction.self, where: #Predicate {
      $0.messageID == targetMessageID
    })
    try modelContext.save()
  }
}
