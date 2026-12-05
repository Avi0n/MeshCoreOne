import Foundation
import SwiftUI

@Observable
@MainActor
final class ChatSearchHighlightState {
  private(set) var tokens: [String] = []
  private(set) var matchingIDs: Set<UUID> = []
  private(set) var focusedMessageID: UUID?
  private(set) var focusPulseToken = 0

  func update(
    tokens: [String],
    matchingIDs: Set<UUID>,
    focusedMessageID: UUID?,
    pulse: Bool
  ) {
    self.tokens = tokens
    self.matchingIDs = matchingIDs
    self.focusedMessageID = focusedMessageID
    if pulse, focusedMessageID != nil {
      focusPulseToken &+= 1
    }
  }

  func clear() {
    tokens = []
    matchingIDs = []
    focusedMessageID = nil
  }
}

extension EnvironmentValues {
  @Entry var chatSearchHighlight: ChatSearchHighlightState?
}
