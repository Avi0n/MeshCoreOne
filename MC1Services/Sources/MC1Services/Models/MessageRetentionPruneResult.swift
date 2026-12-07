import Foundation

public struct MessageRetentionPruneResult: Sendable, Equatable {
  public private(set) var deletedMessages: Int
  public private(set) var deletedRoomMessages: Int
  public private(set) var deletedMessageIDs: Set<UUID>
  public private(set) var affectedConversationIDs: Set<ChatConversationID>
  public private(set) var affectedRoomSessionIDs: Set<UUID>

  public init(
    deletedMessages: Int,
    deletedRoomMessages: Int,
    deletedMessageIDs: Set<UUID>,
    affectedConversationIDs: Set<ChatConversationID>,
    affectedRoomSessionIDs: Set<UUID>
  ) {
    self.deletedMessages = deletedMessages
    self.deletedRoomMessages = deletedRoomMessages
    self.deletedMessageIDs = deletedMessageIDs
    self.affectedConversationIDs = affectedConversationIDs
    self.affectedRoomSessionIDs = affectedRoomSessionIDs
  }

  public var totalDeleted: Int {
    deletedMessages + deletedRoomMessages
  }

  public var didDeleteAny: Bool {
    totalDeleted > 0
  }

  public mutating func formMerge(_ other: MessageRetentionPruneResult) {
    deletedMessages += other.deletedMessages
    deletedRoomMessages += other.deletedRoomMessages
    deletedMessageIDs.formUnion(other.deletedMessageIDs)
    affectedConversationIDs.formUnion(other.affectedConversationIDs)
    affectedRoomSessionIDs.formUnion(other.affectedRoomSessionIDs)
  }

  public func withoutDeletedMessageIDs() -> MessageRetentionPruneResult {
    MessageRetentionPruneResult(
      deletedMessages: deletedMessages,
      deletedRoomMessages: deletedRoomMessages,
      deletedMessageIDs: [],
      affectedConversationIDs: affectedConversationIDs,
      affectedRoomSessionIDs: affectedRoomSessionIDs
    )
  }

  public static let empty = MessageRetentionPruneResult(
    deletedMessages: 0,
    deletedRoomMessages: 0,
    deletedMessageIDs: [],
    affectedConversationIDs: [],
    affectedRoomSessionIDs: []
  )
}
