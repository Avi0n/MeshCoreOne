import Foundation

/// One-shot scroll-to-message intent, bound to the conversation that should
/// consume it so a later open cannot steal another conversation's target.
struct PendingScrollTarget: Equatable, Sendable {
  let kind: ChatRoute.Kind
  let conversationID: UUID
  let messageID: UUID
  let sortDate: Date?
  let highlightTokens: [String]
  let requestID: UUID

  init(
    route: ChatRoute,
    messageID: UUID,
    sortDate: Date? = nil,
    highlightTokens: [String] = [],
    requestID: UUID = UUID()
  ) {
    kind = route.kind
    conversationID = route.conversationID
    self.messageID = messageID
    self.sortDate = sortDate
    self.highlightTokens = highlightTokens
    self.requestID = requestID
  }

  func matches(kind: ChatRoute.Kind, conversationID: UUID) -> Bool {
    self.kind == kind && self.conversationID == conversationID
  }
}
