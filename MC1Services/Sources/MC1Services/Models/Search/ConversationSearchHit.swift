import Foundation

public struct ConversationSearchHit: Identifiable, Sendable, Equatable, Hashable {
  public let id: UUID
  public let sortDate: Date
  public let timestamp: UInt32
  public let displayText: String
  public let senderName: String?
  public let isOutgoing: Bool

  public init(
    id: UUID,
    sortDate: Date,
    timestamp: UInt32,
    displayText: String,
    senderName: String?,
    isOutgoing: Bool
  ) {
    self.id = id
    self.sortDate = sortDate
    self.timestamp = timestamp
    self.displayText = displayText
    self.senderName = senderName
    self.isOutgoing = isOutgoing
  }
}
