import MC1Services
import SwiftUI

extension ChatViewModel {
  // MARK: - Pagination

  /// Load older messages when user scrolls near the top.
  func loadOlderMessages() async {
    await loadPagedMessages(direction: "older") {
      try await timeline.loadOlder()
    }
  }

  /// Load newer messages when scrolling down in a detached historical window.
  func loadNewerMessages() async {
    await loadPagedMessages(direction: "newer") {
      try await timeline.loadNewer()
    }
  }

  private func loadPagedMessages(
    direction: String,
    fetch: () async throws -> [MessageDTO]
  ) async {
    guard let dataStore else { return }

    // Snapshot conversation context before any await — actor reentrancy
    // means currentContact/currentChannel can change during suspensions.
    let contact = currentContact
    let channel = currentChannel

    do {
      let loadedMessages = try await fetch()
      guard !loadedMessages.isEmpty else { return }

      // Register senders from paged-in channel history even while detached so
      // `@`-autocomplete knows senders on screen before returning to live tail.
      if let channel {
        registerChannelSenders(from: loadedMessages, radioID: channel.radioID)
      }

      // Skip reaction indexing on detached historical windows so scroll frames
      // do not evict live tail messages from ReactionService's MessageLRUCache.
      guard !timeline.renderState.hasNewerMessages else { return }

      if let indexing = makeReactionIndexing(contact: contact, channel: channel) {
        await indexMessagesForReactions(
          loadedMessages,
          scope: indexing.scope,
          reactionService: indexing.service,
          dataStore: dataStore
        )
      }
    } catch {
      errorBannerMessage = L10n.Chats.Chats.Error.loadOlderMessagesFailed
      logger.error("Failed to load \(direction) messages: \(error)")
    }
  }
}
