import Foundation
import SwiftData

public extension PersistenceStore {
  private static let cursorHasMoreProbeCount = 1

  // MARK: - Centered Window

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    contactID: UUID,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    try fetchCenteredMessageWindowSync(
      messageID: messageID,
      scope: .dm(radioID: radioID, contactID: contactID),
      olderCount: olderCount,
      newerCount: newerCount
    )
  }

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    channelIndex: UInt8,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    try fetchCenteredMessageWindowSync(
      messageID: messageID,
      scope: .channel(radioID: radioID, channelIndex: channelIndex),
      olderCount: olderCount,
      newerCount: newerCount
    )
  }

  // MARK: - Cursor Paging

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    try fetchCursorPageSync(
      cursor: cursor,
      scope: .dm(radioID: radioID, contactID: contactID),
      direction: .older,
      limit: limit
    )
  }

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    try fetchCursorPageSync(
      cursor: cursor,
      scope: .channel(radioID: radioID, channelIndex: channelIndex),
      direction: .older,
      limit: limit
    )
  }

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    try fetchCursorPageSync(
      cursor: cursor,
      scope: .dm(radioID: radioID, contactID: contactID),
      direction: .newer,
      limit: limit
    )
  }

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    try fetchCursorPageSync(
      cursor: cursor,
      scope: .channel(radioID: radioID, channelIndex: channelIndex),
      direction: .newer,
      limit: limit
    )
  }

  // MARK: - Implementation

  private enum WindowScope {
    case dm(radioID: UUID, contactID: UUID)
    case channel(radioID: UUID, channelIndex: UInt8)

    var isDM: Bool {
      if case .dm = self { return true }
      return false
    }

    func matches(_ dto: MessageDTO) -> Bool {
      switch self {
      case let .dm(radioID, contactID):
        dto.radioID == radioID && dto.contactID == contactID && dto.channelIndex == nil
      case let .channel(radioID, channelIndex):
        dto.radioID == radioID && dto.channelIndex == channelIndex
      }
    }
  }

  private enum CursorDirection {
    case older
    case newer
  }

  private func fetchCenteredMessageWindowSync(
    messageID: UUID,
    scope: WindowScope,
    olderCount: Int,
    newerCount: Int
  ) throws -> CenteredMessageWindow? {
    guard let targetDTO = try fetchMessage(id: messageID),
          scope.matches(targetDTO),
          !targetDTO.isHiddenOutgoingReaction(isDM: scope.isDM) else {
      return nil
    }

    let targetCursor = MessagePageCursor(from: targetDTO)
    let older = try fetchCanonicalPage(
      cursor: targetCursor,
      scope: scope,
      direction: .older,
      limit: max(0, olderCount)
    )
    let newer = try fetchCanonicalPage(
      cursor: targetCursor,
      scope: scope,
      direction: .newer,
      limit: max(0, newerCount)
    )

    let raw = older.messages + [targetDTO] + newer.messages
    let oldestCursor = raw.first.map(MessagePageCursor.init(from:))
    let newestCursor = raw.last.map(MessagePageCursor.init(from:))
    return CenteredMessageWindow(
      messages: MessageDTO.reorderSameSenderClusters(raw),
      hasMoreOlder: older.hasMore,
      hasMoreNewer: newer.hasMore,
      oldestCursor: oldestCursor,
      newestCursor: newestCursor
    )
  }

  private func fetchCursorPageSync(
    cursor: MessagePageCursor,
    scope: WindowScope,
    direction: CursorDirection,
    limit: Int
  ) throws -> MessageCursorPage {
    let boundedLimit = max(0, limit)
    let raw = try fetchCanonicalPage(
      cursor: cursor,
      scope: scope,
      direction: direction,
      limit: boundedLimit
    )
    let boundaryCursor: MessagePageCursor? = switch direction {
    case .older:
      raw.messages.first.map(MessagePageCursor.init(from:))
    case .newer:
      raw.messages.last.map(MessagePageCursor.init(from:))
    }
    return MessageCursorPage(
      messages: MessageDTO.reorderSameSenderClusters(raw.messages),
      hasMore: raw.hasMore,
      boundaryCursor: boundaryCursor
    )
  }

  /// Returns unfiltered messages strictly before/after `cursor` in canonical ascending order.
  private func fetchCanonicalPage(
    cursor: MessagePageCursor,
    scope: WindowScope,
    direction: CursorDirection,
    limit: Int
  ) throws -> (messages: [MessageDTO], hasMore: Bool) {
    let sameDate = try fetchMessagesOnSortDate(cursor.sortDate, scope: scope).filter { dto in
      let rowCursor = MessagePageCursor(from: dto)
      switch direction {
      case .older: return rowCursor.isOlder(than: cursor)
      case .newer: return rowCursor.isNewer(than: cursor)
      }
    }

    let sameDateOrdered = sortOutward(sameDate, direction: direction)

    if sameDateOrdered.count > limit {
      let sliced = Array(sameDateOrdered.prefix(limit))
      let chronological = direction == .older ? Array(sliced.reversed()) : sliced
      return (chronological, true)
    }

    let remaining = limit - sameDateOrdered.count
    if remaining == 0 {
      let probe = try fetchStrictSide(
        of: cursor.sortDate,
        scope: scope,
        direction: direction,
        limit: Self.cursorHasMoreProbeCount
      )
      let chronological = direction == .older ? Array(sameDateOrdered.reversed()) : sameDateOrdered
      return (chronological, !probe.isEmpty)
    }

    let strictRows = try fetchStrictSide(
      of: cursor.sortDate,
      scope: scope,
      direction: direction,
      limit: remaining + Self.cursorHasMoreProbeCount
    )
    let hasMore = strictRows.count > remaining

    let strictSlice: [MessageDTO]
    if !hasMore {
      strictSlice = sortOutward(strictRows, direction: direction)
    } else {
      // UUID is not Comparable in SwiftData SortDescriptor; resolve cutoff sortDate ties in memory.
      let boundaryDate = strictRows[remaining - 1].sortDate
      let beforeBoundary = strictRows.filter { dto in
        direction == .older ? dto.sortDate > boundaryDate : dto.sortDate < boundaryDate
      }
      let beforeBoundaryOrdered = sortOutward(beforeBoundary, direction: direction)
      let tieGroup = try fetchMessagesOnSortDate(boundaryDate, scope: scope)
      let tieGroupOrdered = sortOutward(tieGroup, direction: direction)
      let neededFromBoundary = max(0, remaining - beforeBoundaryOrdered.count)
      strictSlice = beforeBoundaryOrdered + tieGroupOrdered.prefix(neededFromBoundary)
    }

    let combined = sameDateOrdered + strictSlice
    let chronological = direction == .older ? Array(combined.reversed()) : combined
    return (chronological, hasMore)
  }

  private func sortOutward(_ messages: [MessageDTO], direction: CursorDirection) -> [MessageDTO] {
    switch direction {
    case .older:
      messages.sorted { MessagePageCursor(from: $0).isNewer(than: MessagePageCursor(from: $1)) }
    case .newer:
      messages.sorted { MessagePageCursor(from: $0).isOlder(than: MessagePageCursor(from: $1)) }
    }
  }

  /// DM predicates filter only on contactID so SQLite selects the [contactID, sortDate] index;
  /// radioID and channelIndex == nil are verified in Swift on the bounded result set.
  private func fetchMessagesOnSortDate(_ date: Date, scope: WindowScope) throws -> [MessageDTO] {
    let targetDate = date
    let predicate: Predicate<Message> = switch scope {
    case let .dm(_, contactID):
      {
        let targetContactID: UUID? = contactID
        return #Predicate<Message> { message in
          message.contactID == targetContactID && message.sortDate == targetDate
        }
      }()
    case let .channel(radioID, channelIndex):
      {
        let targetRadioID = radioID
        let targetChannelIndex: UInt8? = channelIndex
        return #Predicate<Message> { message in
          message.radioID == targetRadioID
            && message.channelIndex == targetChannelIndex
            && message.sortDate == targetDate
        }
      }()
    }
    let descriptor = FetchDescriptor(predicate: predicate)
    return try modelContext.fetch(descriptor)
      .map { MessageDTO(from: $0) }
      .filter { scope.matches($0) }
  }

  private func fetchStrictSide(
    of date: Date,
    scope: WindowScope,
    direction: CursorDirection,
    limit: Int
  ) throws -> [MessageDTO] {
    let targetDate = date
    let predicate: Predicate<Message> = switch (scope, direction) {
    case let (.dm(_, contactID), .older):
      {
        let targetContactID: UUID? = contactID
        return #Predicate<Message> { message in
          message.contactID == targetContactID && message.sortDate < targetDate
        }
      }()
    case let (.dm(_, contactID), .newer):
      {
        let targetContactID: UUID? = contactID
        return #Predicate<Message> { message in
          message.contactID == targetContactID && message.sortDate > targetDate
        }
      }()
    case let (.channel(radioID, channelIndex), .older):
      {
        let targetRadioID = radioID
        let targetChannelIndex: UInt8? = channelIndex
        return #Predicate<Message> { message in
          message.radioID == targetRadioID
            && message.channelIndex == targetChannelIndex
            && message.sortDate < targetDate
        }
      }()
    case let (.channel(radioID, channelIndex), .newer):
      {
        let targetRadioID = radioID
        let targetChannelIndex: UInt8? = channelIndex
        return #Predicate<Message> { message in
          message.radioID == targetRadioID
            && message.channelIndex == targetChannelIndex
            && message.sortDate > targetDate
        }
      }()
    }

    let order: SortOrder = direction == .older ? .reverse : .forward
    var descriptor = FetchDescriptor(
      predicate: predicate,
      sortBy: [
        SortDescriptor(\Message.sortDate, order: order),
        SortDescriptor(\Message.timestamp, order: order),
        SortDescriptor(\Message.createdAt, order: order)
      ]
    )
    descriptor.fetchLimit = limit
    return try modelContext.fetch(descriptor)
      .map { MessageDTO(from: $0) }
      .filter { scope.matches($0) }
  }
}
