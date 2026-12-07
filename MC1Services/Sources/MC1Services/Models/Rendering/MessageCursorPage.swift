import Foundation

public struct MessageCursorPage: Sendable, Equatable {
  public let messages: [MessageDTO]
  public let hasMore: Bool
  public let boundaryCursor: MessagePageCursor?

  public init(
    messages: [MessageDTO],
    hasMore: Bool,
    boundaryCursor: MessagePageCursor?
  ) {
    self.messages = messages
    self.hasMore = hasMore
    self.boundaryCursor = boundaryCursor
  }
}
