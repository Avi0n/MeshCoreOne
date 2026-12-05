import Foundation
import SwiftData

public extension PersistenceStore {
  func searchAllMessages(
    radioID: UUID,
    query: ChatSearchQuery,
    includeDirect: Bool,
    includeChannels: Bool,
    includeRooms: Bool,
    limit: Int
  ) async throws -> [GlobalMessageSearchHit] {
    guard !query.isEmpty, limit > 0, includeDirect || includeChannels || includeRooms else {
      return []
    }
    try Task.checkCancellation()

    let boundedLimit = min(limit, Self.defaultSearchLimit)
    let fetchLimit = boundedLimit * Self.candidateFetchMultiplier
    let matchesMECP = ChatSearchQuery.matchesAnyMECPPhrase(tokens: query.tokens)

    let visibleContacts = includeDirect ? try fetchVisibleContacts(radioID: radioID) : [:]
    let activeChannels = includeChannels ? try fetchActiveChannels(radioID: radioID) : [:]
    let blockedChannelSenders = activeChannels.isEmpty ? [] : try fetchBlockedSenderNames(radioID: radioID)
    let roomTitles = includeRooms ? try fetchRoomTitles(radioID: radioID) : [:]

    let searchDirect = includeDirect && !visibleContacts.isEmpty
    let searchChannels = includeChannels && !activeChannels.isEmpty

    var messageCandidates: [MessageSearchCandidate] = []
    if searchDirect || searchChannels {
      try Task.checkCancellation()
      messageCandidates = try fetchGlobalMessageCandidates(
        radioID: radioID,
        query: query,
        searchDirect: searchDirect,
        searchChannels: searchChannels,
        matchesMECP: matchesMECP,
        fetchLimit: fetchLimit
      )
    }

    var roomCandidates: [RoomMessageSearchCandidate] = []
    if !roomTitles.isEmpty {
      try Task.checkCancellation()
      roomCandidates = try fetchGlobalRoomCandidates(
        roomIDs: Array(roomTitles.keys),
        query: query,
        matchesMECP: matchesMECP,
        fetchLimit: fetchLimit
      )
    }

    return try await Self.filterGlobalHits(
      messageCandidates: messageCandidates,
      roomCandidates: roomCandidates,
      query: query,
      visibleContacts: visibleContacts,
      activeChannels: activeChannels,
      blockedChannelSenders: blockedChannelSenders,
      roomTitles: roomTitles,
      limit: boundedLimit
    )
  }
}

private extension PersistenceStore {
  struct RankedGlobalHit: Sendable {
    let hit: GlobalMessageSearchHit
    let createdAt: Date
  }

  func fetchVisibleContacts(radioID: UUID) throws -> [UUID: String] {
    let targetRadioID = radioID
    let predicate = #Predicate<Contact> { contact in
      contact.radioID == targetRadioID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.propertiesToFetch = [\.id, \.name, \.nickname, \.typeRawValue, \.isBlocked]
    let contacts = try modelContext.fetch(descriptor)
    var titles: [UUID: String] = [:]
    for contact in contacts {
      guard !contact.isBlocked,
            contact.typeRawValue != ContactType.repeater.rawValue,
            contact.typeRawValue != ContactType.sensor.rawValue else {
        continue
      }
      titles[contact.id] = contact.nickname ?? contact.name
    }
    return titles
  }

  func fetchActiveChannels(radioID: UUID) throws -> [UInt8: (id: UUID, title: String)] {
    let targetRadioID = radioID
    let predicate = #Predicate<Channel> { channel in
      channel.radioID == targetRadioID
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.propertiesToFetch = [\.id, \.index, \.name, \.secret]
    let channels = try modelContext.fetch(descriptor)
    var active: [UInt8: (id: UUID, title: String)] = [:]
    for channel in channels {
      guard !channel.name.isEmpty || !channel.secret.allSatisfy({ $0 == 0 }) else { continue }
      active[channel.index] = (channel.id, channel.name)
    }
    return active
  }

  func fetchRoomTitles(radioID: UUID) throws -> [UUID: String] {
    let targetRadioID = radioID
    let roomRole = RemoteNodeRole.roomServer.rawValue
    let predicate = #Predicate<RemoteNodeSession> { session in
      session.radioID == targetRadioID && session.roleRawValue == roomRole
    }
    var descriptor = FetchDescriptor(predicate: predicate)
    descriptor.propertiesToFetch = [\.id, \.name]
    let sessions = try modelContext.fetch(descriptor)
    var titles: [UUID: String] = [:]
    for session in sessions {
      titles[session.id] = session.name
    }
    return titles
  }

  func fetchGlobalMessageCandidates(
    radioID: UUID,
    query: ChatSearchQuery,
    searchDirect: Bool,
    searchChannels: Bool,
    matchesMECP: Bool,
    fetchLimit: Int
  ) throws -> [MessageSearchCandidate] {
    let primaryToken = query.sqlFilterTokens.first ?? ""
    var candidates: [MessageSearchCandidate]

    if searchDirect, !searchChannels {
      candidates = try fetchMessageSearchCandidates(
        predicate: Self.globalDirectTextPredicate(radioID: radioID, tokens: query.sqlFilterTokens),
        limit: fetchLimit
      )
    } else if !searchDirect, searchChannels {
      candidates = try fetchMessageSearchCandidates(
        predicate: Self.globalChannelTextPredicate(radioID: radioID, token: primaryToken),
        limit: fetchLimit
      )
      if !primaryToken.isEmpty {
        try candidates.append(contentsOf: fetchMessageSearchCandidates(
          predicate: Self.globalChannelSenderPredicate(radioID: radioID, token: primaryToken),
          limit: fetchLimit
        ))
      }
    } else {
      candidates = try fetchMessageSearchCandidates(
        predicate: Self.globalAllTextPredicate(radioID: radioID, token: primaryToken),
        limit: fetchLimit
      )
      if !primaryToken.isEmpty {
        try candidates.append(contentsOf: fetchMessageSearchCandidates(
          predicate: Self.globalChannelSenderPredicate(radioID: radioID, token: primaryToken),
          limit: fetchLimit
        ))
      }
    }

    if matchesMECP {
      try candidates.append(contentsOf: fetchMessageSearchCandidates(
        predicate: Self.globalMECPPredicate(
          radioID: radioID,
          searchDirect: searchDirect,
          searchChannels: searchChannels
        ),
        limit: Self.mecpCandidateLimit
      ))
    }

    return candidates
  }

  func fetchGlobalRoomCandidates(
    roomIDs: [UUID],
    query: ChatSearchQuery,
    matchesMECP: Bool,
    fetchLimit: Int
  ) throws -> [RoomMessageSearchCandidate] {
    let usesHexAuthorSearch = query.tokens.contains { token in
      token.count <= Self.maxRoomHexPrefixLength && token.allSatisfy(\.isHexDigit)
    }
    if usesHexAuthorSearch {
      return try fetchInChunks(keys: roomIDs) { chunk in
        let sessionChunk = chunk
        let predicate = #Predicate<RoomMessage> { message in
          sessionChunk.contains(message.sessionID)
        }
        return try fetchRoomSearchCandidates(predicate: predicate, limit: Self.roomHexScanLimit)
      }
    }

    let primaryToken = query.sqlFilterTokens.first ?? ""
    var candidates = try fetchInChunks(keys: roomIDs) { chunk in
      let sessionChunk = chunk
      let predicate = #Predicate<RoomMessage> { message in
        sessionChunk.contains(message.sessionID) && message.text.localizedStandardContains(primaryToken)
      }
      return try fetchRoomSearchCandidates(predicate: predicate, limit: fetchLimit)
    }

    if !primaryToken.isEmpty {
      let authorRows = try fetchInChunks(keys: roomIDs) { chunk in
        let sessionChunk = chunk
        let predicate = #Predicate<RoomMessage> { message in
          if let author = message.authorName {
            sessionChunk.contains(message.sessionID) && author.localizedStandardContains(primaryToken)
          } else {
            false
          }
        }
        return try fetchRoomSearchCandidates(predicate: predicate, limit: fetchLimit)
      }
      candidates.append(contentsOf: authorRows)
    }

    if matchesMECP {
      let prefix = Self.mecpWirePrefix
      let mecpRows = try fetchInChunks(keys: roomIDs) { chunk in
        let sessionChunk = chunk
        let predicate = #Predicate<RoomMessage> { message in
          sessionChunk.contains(message.sessionID) && message.text.starts(with: prefix)
        }
        return try fetchRoomSearchCandidates(predicate: predicate, limit: Self.mecpCandidateLimit)
      }
      candidates.append(contentsOf: mecpRows)
    }

    return candidates
  }

  static func globalMECPPredicate(
    radioID: UUID,
    searchDirect: Bool,
    searchChannels: Bool
  ) -> Predicate<Message> {
    let targetRadioID = radioID
    let prefix = Self.mecpWirePrefix
    if searchDirect, !searchChannels {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.starts(with: prefix)
      }
    }
    if !searchDirect, searchChannels {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex != nil
          && message.reactionTargetMessageID == nil
          && message.text.starts(with: prefix)
      }
    }
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.reactionTargetMessageID == nil
        && message.text.starts(with: prefix)
    }
  }

  static func globalDirectTextPredicate(radioID: UUID, tokens: [String]) -> Predicate<Message> {
    let targetRadioID = radioID
    let t0 = tokens.indices.contains(0) ? tokens[0] : nil
    let t1 = tokens.indices.contains(1) ? tokens[1] : nil
    let t2 = tokens.indices.contains(2) ? tokens[2] : nil
    let t3 = tokens.indices.contains(3) ? tokens[3] : nil

    if let t0, let t1, let t2, let t3 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
          && message.text.localizedStandardContains(t1)
          && message.text.localizedStandardContains(t2)
          && message.text.localizedStandardContains(t3)
      }
    }
    if let t0, let t1, let t2 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
          && message.text.localizedStandardContains(t1)
          && message.text.localizedStandardContains(t2)
      }
    }
    if let t0, let t1 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
          && message.text.localizedStandardContains(t1)
      }
    }
    if let t0 {
      return #Predicate<Message> { message in
        message.radioID == targetRadioID
          && message.channelIndex == nil
          && message.reactionTargetMessageID == nil
          && message.text.localizedStandardContains(t0)
      }
    }
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.channelIndex == nil
        && message.reactionTargetMessageID == nil
    }
  }

  static func globalChannelTextPredicate(radioID: UUID, token: String) -> Predicate<Message> {
    let targetRadioID = radioID
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.channelIndex != nil
        && message.reactionTargetMessageID == nil
        && message.text.localizedStandardContains(token)
    }
  }

  static func globalAllTextPredicate(radioID: UUID, token: String) -> Predicate<Message> {
    let targetRadioID = radioID
    return #Predicate<Message> { message in
      message.radioID == targetRadioID
        && message.reactionTargetMessageID == nil
        && message.text.localizedStandardContains(token)
    }
  }

  static func globalChannelSenderPredicate(radioID: UUID, token: String) -> Predicate<Message> {
    let targetRadioID = radioID
    return #Predicate<Message> { message in
      if let sender = message.senderNodeName {
        message.radioID == targetRadioID
          && message.channelIndex != nil
          && message.reactionTargetMessageID == nil
          && sender.localizedStandardContains(token)
      } else {
        false
      }
    }
  }

  nonisolated static func filterGlobalHits(
    messageCandidates: [MessageSearchCandidate],
    roomCandidates: [RoomMessageSearchCandidate],
    query: ChatSearchQuery,
    visibleContacts: [UUID: String],
    activeChannels: [UInt8: (id: UUID, title: String)],
    blockedChannelSenders: Set<String>,
    roomTitles: [UUID: String],
    limit: Int
  ) async throws -> [GlobalMessageSearchHit] {
    var ranked: [RankedGlobalHit] = []
    ranked.reserveCapacity(min(messageCandidates.count + roomCandidates.count, limit))

    var seenMessageIDs: Set<UUID> = []
    for (index, candidate) in messageCandidates.enumerated() {
      if index.isMultiple(of: Self.cancellationStride) {
        try Task.checkCancellation()
      }
      guard seenMessageIDs.insert(candidate.id).inserted else { continue }
      guard !candidate.isHiddenReaction else { continue }

      if let channelIndex = candidate.channelIndex {
        guard let channelInfo = activeChannels[channelIndex] else { continue }
        if !candidate.isOutgoing,
           let senderName = candidate.senderNodeName,
           blockedChannelSenders.contains(senderName) {
          continue
        }
        guard query.matches(
          rawText: candidate.text,
          senderName: candidate.senderNodeName,
          fallbackHexPrefix: nil
        ) else {
          continue
        }
        ranked.append(RankedGlobalHit(
          hit: GlobalMessageSearchHit(
            id: candidate.id,
            conversationID: channelInfo.id,
            conversationKind: .channel,
            channelIndex: channelIndex,
            conversationTitle: channelInfo.title,
            senderName: candidate.isOutgoing ? nil : candidate.senderNodeName,
            isOutgoing: candidate.isOutgoing,
            displayText: ChatSearchQuery.normalizeSearchableText(candidate.text),
            sortDate: candidate.sortDate,
            timestamp: candidate.timestamp
          ),
          createdAt: candidate.createdAt
        ))
      } else {
        guard let contactID = candidate.contactID,
              let contactTitle = visibleContacts[contactID],
              query.matches(rawText: candidate.text, senderName: nil, fallbackHexPrefix: nil) else {
          continue
        }
        ranked.append(RankedGlobalHit(
          hit: GlobalMessageSearchHit(
            id: candidate.id,
            conversationID: contactID,
            conversationKind: .direct,
            channelIndex: nil,
            conversationTitle: contactTitle,
            senderName: nil,
            isOutgoing: candidate.isOutgoing,
            displayText: ChatSearchQuery.normalizeSearchableText(candidate.text),
            sortDate: candidate.sortDate,
            timestamp: candidate.timestamp
          ),
          createdAt: candidate.createdAt
        ))
      }
    }

    var seenRoomIDs: Set<UUID> = []
    for (index, candidate) in roomCandidates.enumerated() {
      if index.isMultiple(of: Self.cancellationStride) {
        try Task.checkCancellation()
      }
      guard seenRoomIDs.insert(candidate.id).inserted else { continue }
      guard let roomTitle = roomTitles[candidate.sessionID],
            query.matches(
              rawText: candidate.text,
              senderName: candidate.authorName,
              fallbackHexPrefix: candidate.fallbackHexPrefix
            ) else {
        continue
      }
      ranked.append(RankedGlobalHit(
        hit: GlobalMessageSearchHit(
          id: candidate.id,
          conversationID: candidate.sessionID,
          conversationKind: .room,
          channelIndex: nil,
          conversationTitle: roomTitle,
          senderName: candidate.isFromSelf ? nil : candidate.displaySenderName,
          isOutgoing: candidate.isFromSelf,
          displayText: ChatSearchQuery.normalizeSearchableText(candidate.text),
          sortDate: Date(timeIntervalSince1970: TimeInterval(candidate.timestamp)),
          timestamp: candidate.timestamp
        ),
        createdAt: candidate.createdAt
      ))
    }

    ranked.sort { lhs, rhs in
      if lhs.hit.sortDate != rhs.hit.sortDate {
        return lhs.hit.sortDate > rhs.hit.sortDate
      }
      if lhs.hit.timestamp != rhs.hit.timestamp {
        return lhs.hit.timestamp > rhs.hit.timestamp
      }
      return lhs.createdAt > rhs.createdAt
    }

    return ranked.prefix(limit).map(\.hit)
  }
}
