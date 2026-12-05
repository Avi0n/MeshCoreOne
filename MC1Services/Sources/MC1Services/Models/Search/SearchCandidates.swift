import Foundation

struct MessageSearchCandidate: Sendable {
  let id: UUID
  let radioID: UUID
  let contactID: UUID?
  let channelIndex: UInt8?
  let text: String
  let sortDate: Date
  let timestamp: UInt32
  let createdAt: Date
  let directionRawValue: Int
  let statusRawValue: Int
  let senderNodeName: String?
  let reactionTargetMessageID: UUID?

  init(from message: Message) {
    id = message.id
    radioID = message.radioID
    contactID = message.contactID
    channelIndex = message.channelIndex
    text = message.text
    sortDate = message.sortDate
    timestamp = message.timestamp
    createdAt = message.createdAt
    directionRawValue = message.directionRawValue
    statusRawValue = message.statusRawValue
    senderNodeName = message.senderNodeName
    reactionTargetMessageID = message.reactionTargetMessageID
  }

  var isOutgoing: Bool {
    directionRawValue == MessageDirection.outgoing.rawValue
  }

  var isHiddenReaction: Bool {
    if reactionTargetMessageID != nil { return true }
    let isDM = channelIndex == nil
    if directionRawValue == MessageDirection.outgoing.rawValue {
      let isReaction = isDM ? ReactionParser.parseDM(text) != nil : ReactionParser.parse(text) != nil
      return isReaction && statusRawValue != MessageStatus.failed.rawValue
    }
    return ReactionParser.isReactionText(text, isDM: isDM)
  }
}

struct RoomMessageSearchCandidate: Sendable {
  let id: UUID
  let sessionID: UUID
  let text: String
  let authorName: String?
  let authorKeyPrefix: Data
  let timestamp: UInt32
  let createdAt: Date
  let isFromSelf: Bool

  init(from message: RoomMessage) {
    id = message.id
    sessionID = message.sessionID
    text = message.text
    authorName = message.authorName
    authorKeyPrefix = message.authorKeyPrefix
    timestamp = message.timestamp
    createdAt = message.createdAt
    isFromSelf = message.isFromSelf
  }

  var fallbackHexPrefix: String? {
    guard authorName == nil else { return nil }
    return authorKeyPrefix.map { String(format: "%02X", $0) }.joined()
  }

  var displaySenderName: String {
    authorName ?? authorKeyPrefix.map { String(format: "%02X", $0) }.joined()
  }
}
