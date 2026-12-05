import Foundation
import SwiftData

public extension PersistenceStore {
  private static let defaultSearchLimit = 200
  private static let candidateFetchMultiplier = 4
  private static let mecpCandidateLimit = 200
  private static let roomHexScanLimit = 2000
  private static let cancellationStride = 500
  private static let mecpWirePrefix = "MECP/"
  private static let maxRoomHexPrefixLength = 8

  func searchDirectMessages(
    radioID: UUID,
    contactID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    guard !query.isEmpty, limit > 0 else { return [] }
    try Task.checkCancellation()

    let boundedLimit = min(limit, Self.defaultSearchLimit)
    let fetchLimit = boundedLimit * Self.candidateFetchMultiplier
    let predicate = Self.directMessageSearchPredicate(
      radioID: radioID,
      contactID: contactID,
      tokens: query.sqlFilterTokens
    )
    var candidates = try fetchMessageSearchCandidates(predicate: predicate, limit: fetchLimit)

    if ChatSearchQuery.matchesAnyMECPPhrase(tokens: query.tokens) {
      let targetRadioID = radioID
      let targetContactID: UUID? = contactID
      let prefix = Self.mecpWirePrefix
      let mecpPredicate = #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.contactID == targetContactID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.starts(with: prefix)
      }
      let mecpCandidates = try fetchMessageSearchCandidates(
        predicate: mecpPredicate,
        limit: Self.mecpCandidateLimit
      )
      candidates.append(contentsOf: mecpCandidates)
    }

    return try await Self.filterMessageHits(
      candidates: candidates,
      query: query,
      isDM: true,
      blockedChannelSenders: [],
      limit: boundedLimit
    )
  }

  func searchChannelMessages(
    radioID: UUID,
    channelIndex: UInt8,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    guard !query.isEmpty, limit > 0 else { return [] }
    try Task.checkCancellation()

    guard try hasActiveChannel(radioID: radioID, channelIndex: channelIndex) else {
      return []
    }

    let blockedSenders = try fetchBlockedSenderNames(radioID: radioID)
    let boundedLimit = min(limit, Self.defaultSearchLimit)
    let fetchLimit = boundedLimit * Self.candidateFetchMultiplier
    let primaryToken = query.sqlFilterTokens.first ?? ""

    var candidates = try fetchMessageSearchCandidates(
      predicate: Self.channelTextSearchPredicate(
        radioID: radioID,
        channelIndex: channelIndex,
        token: primaryToken
      ),
      limit: fetchLimit
    )

    if !primaryToken.isEmpty {
      let senderCandidates = try fetchMessageSearchCandidates(
        predicate: Self.channelSenderSearchPredicate(
          radioID: radioID,
          channelIndex: channelIndex,
          token: primaryToken
        ),
        limit: fetchLimit
      )
      candidates.append(contentsOf: senderCandidates)
    }

    if ChatSearchQuery.matchesAnyMECPPhrase(tokens: query.tokens) {
      let targetRadioID = radioID
      let targetChannelIndex: UInt8? = channelIndex
      let prefix = Self.mecpWirePrefix
      let mecpPredicate = #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == targetChannelIndex
          && message.reactionTargetMessageID == nil
          && message.text.starts(with: prefix)
      }
      let mecpCandidates = try fetchMessageSearchCandidates(
        predicate: mecpPredicate,
        limit: Self.mecpCandidateLimit
      )
      candidates.append(contentsOf: mecpCandidates)
    }

    return try await Self.filterMessageHits(
      candidates: candidates,
      query: query,
      isDM: false,
      blockedChannelSenders: blockedSenders,
      limit: boundedLimit
    )
  }

  func searchRoomMessages(
    radioID: UUID,
    sessionID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    guard !query.isEmpty, limit > 0 else { return [] }
    try Task.checkCancellation()

    guard try hasRoomSession(radioID: radioID, sessionID: sessionID) else {
      return []
    }

    let boundedLimit = min(limit, Self.defaultSearchLimit)
    let usesHexAuthorSearch = query.tokens.contains { token in
      token.count <= Self.maxRoomHexPrefixLength && token.allSatisfy(\.isHexDigit)
    }

    var candidates: [RoomMessageSearchCandidate]
    if usesHexAuthorSearch {
      let targetSessionID = sessionID
      let allPredicate = #Predicate<RoomMessage> { message in
        message.sessionID == targetSessionID
      }
      candidates = try fetchRoomSearchCandidates(predicate: allPredicate, limit: Self.roomHexScanLimit)
    } else {
      let primaryToken = query.sqlFilterTokens.first ?? ""
      let fetchLimit = boundedLimit * Self.candidateFetchMultiplier
      candidates = try fetchRoomSearchCandidates(
        predicate: Self.roomTextSearchPredicate(sessionID: sessionID, token: primaryToken),
        limit: fetchLimit
      )

      if !primaryToken.isEmpty {
        let authorCandidates = try fetchRoomSearchCandidates(
          predicate: Self.roomAuthorSearchPredicate(sessionID: sessionID, token: primaryToken),
          limit: fetchLimit
        )
        candidates.append(contentsOf: authorCandidates)
      }

      if ChatSearchQuery.matchesAnyMECPPhrase(tokens: query.tokens) {
        let targetSessionID = sessionID
        let prefix = Self.mecpWirePrefix
        let mecpPredicate = #Predicate<RoomMessage> { message in
          message.sessionID == targetSessionID && message.text.starts(with: prefix)
        }
        let mecpCandidates = try fetchRoomSearchCandidates(
          predicate: mecpPredicate,
          limit: Self.mecpCandidateLimit
        )
        candidates.append(contentsOf: mecpCandidates)
      }
    }

    return try await Self.filterRoomHits(
      candidates: candidates,
      query: query,
      limit: boundedLimit
    )
  }

  // MARK: - Validation & Helpers

  private func hasActiveChannel(radioID: UUID, channelIndex: UInt8) throws -> Bool {
    let targetRadioID = radioID
    let targetIndex = channelIndex
    let predicate = #Predicate<Channel> { channel in
      channel.radioID == targetRadioID && channel.index == targetIndex
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.propertiesToFetch = [\.name, \.secret]
    descriptor.fetchLimit = 1
    guard let channel = try modelContext.fetch(descriptor).first else { return false }
    return !channel.name.isEmpty || !channel.secret.isEmpty
  }

  private func hasRoomSession(radioID: UUID, sessionID: UUID) throws -> Bool {
    let targetRadioID = radioID
    let targetSessionID = sessionID
    let roomRole = RemoteNodeRole.roomServer.rawValue
    let predicate = #Predicate<RemoteNodeSession> { session in
      session.id == targetSessionID
        && session.radioID == targetRadioID
        && session.roleRawValue == roomRole
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.fetchLimit = 1
    return try modelContext.fetchCount(descriptor) > 0
  }

  private func fetchBlockedSenderNames(radioID: UUID) throws -> Set<String> {
    let targetRadioID = radioID
    let blockedSenderPredicate = #Predicate<BlockedChannelSender> { entry in
      entry.radioID == targetRadioID
    }
    var blockedDescriptor = FetchDescriptor(predicate: blockedSenderPredicate)
    blockedDescriptor.propertiesToFetch = [\.name]
    let blockedEntries = try modelContext.fetch(blockedDescriptor)

    let blockedContactPredicate = #Predicate<Contact> { contact in
      contact.radioID == targetRadioID && contact.isBlocked
    }
    var contactDescriptor = FetchDescriptor(predicate: blockedContactPredicate)
    contactDescriptor.propertiesToFetch = [\.name]
    let blockedContacts = try modelContext.fetch(contactDescriptor)

    var names = Set(blockedEntries.map(\.name))
    for contact in blockedContacts {
      names.insert(contact.name)
    }
    return names
  }

  private func fetchMessageSearchCandidates(
    predicate: Predicate<Message>,
    limit: Int
  ) throws -> [MessageSearchCandidate] {
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: .reverse),
        SortDescriptor(\Message.timestamp, order: .reverse),
        SortDescriptor(\Message.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = limit
    descriptor.propertiesToFetch = [
      \.id,
      \.radioID,
      \.contactID,
      \.channelIndex,
      \.text,
      \.sortDate,
      \.timestamp,
      \.createdAt,
      \.directionRawValue,
      \.statusRawValue,
      \.senderNodeName,
      \.reactionTargetMessageID
    ]
    return try modelContext.fetch(descriptor).map(MessageSearchCandidate.init(from:))
  }

  private func fetchRoomSearchCandidates(
    predicate: Predicate<RoomMessage>,
    limit: Int
  ) throws -> [RoomMessageSearchCandidate] {
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\RoomMessage.timestamp, order: .reverse),
        SortDescriptor(\RoomMessage.createdAt, order: .reverse)
      ]
    )
    descriptor.fetchLimit = limit
    descriptor.propertiesToFetch = [
      \.id,
      \.sessionID,
      \.text,
      \.authorName,
      \.authorKeyPrefix,
      \.timestamp,
      \.createdAt,
      \.isFromSelf
    ]
    return try modelContext.fetch(descriptor).map(RoomMessageSearchCandidate.init(from:))
  }

  // MARK: - Predicates

  private static func directMessageSearchPredicate(
    radioID: UUID,
    contactID: UUID,
    tokens: [String]
  ) -> Predicate<Message> {
    let targetRadioID = radioID
    let targetContactID: UUID? = contactID
    let t0 = tokens.indices.contains(0) ? tokens[0] : nil
    let t1 = tokens.indices.contains(1) ? tokens[1] : nil

    if let t0, let t1 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.contactID == targetContactID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
          && message.text.localizedStandardContains(t1)
      }
    }
    if let t0 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.contactID == targetContactID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
      }
    }
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.contactID == targetContactID
        && message.channelIndex == nil
        && message.reactionTargetMessageID == nil
    }
  }

  private static func channelTextSearchPredicate(
    radioID: UUID,
    channelIndex: UInt8,
    token: String
  ) -> Predicate<Message> {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.channelIndex == targetChannelIndex
        && message.reactionTargetMessageID == nil
        && message.text.localizedStandardContains(token)
    }
  }

  private static func channelSenderSearchPredicate(
    radioID: UUID,
    channelIndex: UInt8,
    token: String
  ) -> Predicate<Message> {
    let targetRadioID = radioID
    let targetChannelIndex: UInt8? = channelIndex
    return #Predicate<Message> { message in
      if let sender = message.senderNodeName {
        message.radioID == targetRadioID
          && message.channelIndex == targetChannelIndex
          && message.reactionTargetMessageID == nil
          && sender.localizedStandardContains(token)
      } else {
        false
      }
    }
  }

  private static func roomTextSearchPredicate(
    sessionID: UUID,
    token: String
  ) -> Predicate<RoomMessage> {
    let targetSessionID = sessionID
    return #Predicate<RoomMessage> { message in
      message.sessionID == targetSessionID && message.text.localizedStandardContains(token)
    }
  }

  private static func roomAuthorSearchPredicate(
    sessionID: UUID,
    token: String
  ) -> Predicate<RoomMessage> {
    let targetSessionID = sessionID
    return #Predicate<RoomMessage> { message in
      if let author = message.authorName {
        message.sessionID == targetSessionID && author.localizedStandardContains(token)
      } else {
        false
      }
    }
  }

  // MARK: - Off-Actor Post-Filtering

  private nonisolated static func filterMessageHits(
    candidates: [MessageSearchCandidate],
    query: ChatSearchQuery,
    isDM: Bool,
    blockedChannelSenders: Set<String>,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    var seenIDs: Set<UUID> = []
    var matched: [(candidate: MessageSearchCandidate, displayText: String)] = []
    matched.reserveCapacity(min(candidates.count, limit))

    for (index, candidate) in candidates.enumerated() {
      if index.isMultiple(of: Self.cancellationStride) {
        try Task.checkCancellation()
      }
      guard seenIDs.insert(candidate.id).inserted else { continue }
      guard !candidate.isHiddenReaction else { continue }
      if !isDM, !candidate.isOutgoing,
         let senderName = candidate.senderNodeName,
         blockedChannelSenders.contains(senderName) {
        continue
      }
      guard query.matches(
        rawText: candidate.text,
        senderName: isDM ? nil : candidate.senderNodeName,
        fallbackHexPrefix: nil
      ) else {
        continue
      }
      matched.append((candidate, ChatSearchQuery.normalizeSearchableText(candidate.text)))
    }

    matched.sort { lhs, rhs in
      if lhs.candidate.sortDate != rhs.candidate.sortDate {
        return lhs.candidate.sortDate > rhs.candidate.sortDate
      }
      if lhs.candidate.timestamp != rhs.candidate.timestamp {
        return lhs.candidate.timestamp > rhs.candidate.timestamp
      }
      return lhs.candidate.createdAt > rhs.candidate.createdAt
    }

    return matched.prefix(limit).map { item in
      ConversationSearchHit(
        id: item.candidate.id,
        sortDate: item.candidate.sortDate,
        timestamp: item.candidate.timestamp,
        displayText: item.displayText,
        senderName: isDM ? nil : item.candidate.senderNodeName,
        isOutgoing: item.candidate.isOutgoing
      )
    }
  }

  private nonisolated static func filterRoomHits(
    candidates: [RoomMessageSearchCandidate],
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    var seenIDs: Set<UUID> = []
    var matched: [(candidate: RoomMessageSearchCandidate, displayText: String)] = []
    matched.reserveCapacity(min(candidates.count, limit))

    for (index, candidate) in candidates.enumerated() {
      if index.isMultiple(of: Self.cancellationStride) {
        try Task.checkCancellation()
      }
      guard seenIDs.insert(candidate.id).inserted else { continue }
      guard query.matches(
        rawText: candidate.text,
        senderName: candidate.authorName,
        fallbackHexPrefix: candidate.fallbackHexPrefix
      ) else {
        continue
      }
      matched.append((candidate, ChatSearchQuery.normalizeSearchableText(candidate.text)))
    }

    matched.sort { lhs, rhs in
      if lhs.candidate.timestamp != rhs.candidate.timestamp {
        return lhs.candidate.timestamp > rhs.candidate.timestamp
      }
      return lhs.candidate.createdAt > rhs.candidate.createdAt
    }

    return matched.prefix(limit).map { item in
      ConversationSearchHit(
        id: item.candidate.id,
        sortDate: Date(timeIntervalSince1970: TimeInterval(item.candidate.timestamp)),
        timestamp: item.candidate.timestamp,
        displayText: item.displayText,
        senderName: item.candidate.isFromSelf ? nil : item.candidate.displaySenderName,
        isOutgoing: item.candidate.isFromSelf
      )
    }
  }
}
