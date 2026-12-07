import Foundation

public struct MessagePageCursor: Sendable, Equatable {
  public let sortDate: Date
  public let timestamp: UInt32
  public let createdAt: Date
  public let id: UUID

  public init(sortDate: Date, timestamp: UInt32, createdAt: Date, id: UUID) {
    self.sortDate = sortDate
    self.timestamp = timestamp
    self.createdAt = createdAt
    self.id = id
  }

  public init(from dto: MessageDTO) {
    self.init(
      sortDate: dto.sortDate,
      timestamp: dto.timestamp,
      createdAt: dto.createdAt,
      id: dto.id
    )
  }

  init(from message: Message) {
    self.init(
      sortDate: message.sortDate,
      timestamp: message.timestamp,
      createdAt: message.createdAt,
      id: message.id
    )
  }

  public func isOlder(than other: MessagePageCursor) -> Bool {
    if sortDate != other.sortDate { return sortDate < other.sortDate }
    if timestamp != other.timestamp { return timestamp < other.timestamp }
    if createdAt != other.createdAt { return createdAt < other.createdAt }
    return id.uuidString < other.id.uuidString
  }

  public func isNewer(than other: MessagePageCursor) -> Bool {
    other.isOlder(than: self)
  }

  public static func boundaries(in messages: [MessageDTO]) -> (oldest: MessagePageCursor?, newest: MessagePageCursor?) {
    guard let first = messages.first else { return (nil, nil) }
    var oldest = MessagePageCursor(from: first)
    var newest = oldest
    for message in messages.dropFirst() {
      let cursor = MessagePageCursor(from: message)
      if cursor.isOlder(than: oldest) { oldest = cursor }
      if cursor.isNewer(than: newest) { newest = cursor }
    }
    return (oldest, newest)
  }
}
