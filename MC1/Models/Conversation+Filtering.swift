import Foundation

extension [Conversation] {
  /// Filters conversations by category and search text
  /// - Parameters:
  ///   - filter: Filter category
  ///   - searchText: Search string to match against display names
  /// - Returns: Filtered array of conversations
  func filtered(by filter: ChatFilter, searchText: String) -> [Conversation] {
    if !searchText.isEmpty {
      let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return [] }
      let scoped: [Conversation] = switch filter {
      case .all, .unread:
        self
      case .directMessages:
        self.filter {
          if case .direct = $0 { return true }
          return false
        }
      case .channels:
        self.filter {
          if case .channel = $0 { return true }
          return false
        }
      case .rooms:
        self.filter {
          if case .room = $0 { return true }
          return false
        }
      }
      return scoped.filter { conversation in
        conversation.displayName.localizedStandardContains(trimmed)
      }
    }

    switch filter {
    case .all:
      return self
    case .unread:
      return self.filter { $0.isUnread && !$0.isMuted }
    case .directMessages:
      return self.filter {
        if case .direct = $0 { return true }
        return false
      }
    case .channels:
      return self.filter {
        if case .channel = $0 { return true }
        return false
      }
    case .rooms:
      return self.filter {
        if case .room = $0 { return true }
        return false
      }
    }
  }
}
