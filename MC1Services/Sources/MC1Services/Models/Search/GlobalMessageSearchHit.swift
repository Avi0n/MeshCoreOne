import Foundation

public struct GlobalMessageSearchHit: Identifiable, Sendable, Equatable, Hashable {
  public enum ConversationKind: UInt8, Sendable, Equatable, Hashable {
    case direct
    case channel
    case room
  }

  public let id: UUID
  public let conversationID: UUID
  public let conversationKind: ConversationKind
  public let channelIndex: UInt8?
  public let conversationTitle: String
  public let senderName: String?
  public let isOutgoing: Bool
  public let displayText: String
  public let sortDate: Date
  public let timestamp: UInt32

  public init(
    id: UUID,
    conversationID: UUID,
    conversationKind: ConversationKind,
    channelIndex: UInt8?,
    conversationTitle: String,
    senderName: String?,
    isOutgoing: Bool,
    displayText: String,
    sortDate: Date,
    timestamp: UInt32
  ) {
    self.id = id
    self.conversationID = conversationID
    self.conversationKind = conversationKind
    self.channelIndex = channelIndex
    self.conversationTitle = conversationTitle
    self.senderName = senderName
    self.isOutgoing = isOutgoing
    self.displayText = displayText
    self.sortDate = sortDate
    self.timestamp = timestamp
  }
}
