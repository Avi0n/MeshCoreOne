import Foundation

public struct CenteredMessageWindow: Sendable, Equatable {
  public let messages: [MessageDTO]
  public let hasMoreOlder: Bool
  public let hasMoreNewer: Bool
  public let oldestCursor: MessagePageCursor?
  public let newestCursor: MessagePageCursor?

  public init(
    messages: [MessageDTO],
    hasMoreOlder: Bool,
    hasMoreNewer: Bool,
    oldestCursor: MessagePageCursor?,
    newestCursor: MessagePageCursor?
  ) {
    self.messages = messages
    self.hasMoreOlder = hasMoreOlder
    self.hasMoreNewer = hasMoreNewer
    self.oldestCursor = oldestCursor
    self.newestCursor = newestCursor
  }
}
