import Foundation

/// One-shot scroll-to-message intent, bound to the conversation that should
/// consume it so a later open cannot steal another conversation's target.
struct PendingScrollTarget: Equatable, Sendable {
  enum DeliveryMode: Equatable, Sendable {
    /// Page older from the current window until the target appears (e.g., reaction notifications).
    case pageOlder
    /// Open or jump directly to a bounded centered window around `messageID` (e.g., global search).
    case centeredWindow
  }

  let kind: ChatRoute.Kind
  let conversationID: UUID
  let messageID: UUID
  let deliveryMode: DeliveryMode
  let highlightTokens: [String]
  let requestID: UUID

  init(
    route: ChatRoute,
    messageID: UUID,
    deliveryMode: DeliveryMode = .pageOlder,
    highlightTokens: [String] = [],
    requestID: UUID = UUID()
  ) {
    kind = route.kind
    conversationID = route.conversationID
    self.messageID = messageID
    self.deliveryMode = deliveryMode
    self.highlightTokens = highlightTokens
    self.requestID = requestID
  }

  func matches(kind: ChatRoute.Kind, conversationID: UUID) -> Bool {
    self.kind == kind && self.conversationID == conversationID
  }
}
