import Foundation
import MC1Services
import OSLog
import SwiftUI

private let logger = Logger(subsystem: "com.mc1", category: "ChatSearchState")

@Observable
@MainActor
final class ChatSearchState {
  enum Scope: Equatable, Sendable {
    case dm(radioID: UUID, contactID: UUID, title: String)
    case channel(radioID: UUID, channelIndex: UInt8, title: String)
    case room(radioID: UUID, sessionID: UUID, title: String, isDisconnected: Bool)

    var title: String {
      switch self {
      case let .dm(_, _, title),
           let .channel(_, _, title),
           let .room(_, _, title, _):
        title
      }
    }

    var isDisconnectedRoom: Bool {
      if case let .room(_, _, _, isDisconnected) = self {
        return isDisconnected
      }
      return false
    }
  }

  private static let defaultDebounceDuration: Duration = .milliseconds(150)
  private static let announcementDebounceDuration: Duration = .milliseconds(350)
  private static let defaultTransientHighlightDuration: Duration = .seconds(6)
  private static let defaultResultLimit = 200

  var isActive = false
  var queryText = ""
  private(set) var hits: [ConversationSearchHit] = []
  private(set) var currentHitIndex: Int?
  private(set) var isSearching = false
  private(set) var isJumping = false
  var isShowingResultsSheet = false
  private(set) var inlineErrorMessage: String?

  let highlight = ChatSearchHighlightState()

  @ObservationIgnored private var dataStoreProvider: @MainActor () -> DataStore? = { nil }
  @ObservationIgnored private var scope: Scope?
  @ObservationIgnored private var onJumpToHit: (@MainActor (ConversationSearchHit) async -> Bool)?

  @ObservationIgnored private let debounceDuration: Duration
  @ObservationIgnored private let transientHighlightDuration: Duration
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  @ObservationIgnored private var jumpGeneration: UInt64 = 0
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var jumpTask: Task<Void, Never>?
  @ObservationIgnored private var announcementTask: Task<Void, Never>?
  @ObservationIgnored private var transientHighlightTask: Task<Void, Never>?

  #if DEBUG
    @ObservationIgnored var testBeforeSearchHook: (@MainActor () async -> Void)?
  #endif

  init(
    debounceDuration: Duration = ChatSearchState.defaultDebounceDuration,
    transientHighlightDuration: Duration = ChatSearchState.defaultTransientHighlightDuration
  ) {
    self.debounceDuration = debounceDuration
    self.transientHighlightDuration = transientHighlightDuration
  }

  var scopeTitle: String {
    scope?.title ?? ""
  }

  var isDisconnectedRoom: Bool {
    scope?.isDisconnectedRoom ?? false
  }

  var canStepOlder: Bool {
    guard let currentHitIndex else { return false }
    return currentHitIndex < hits.count - 1
  }

  var canStepNewer: Bool {
    guard let currentHitIndex else { return false }
    return currentHitIndex > 0
  }

  var currentHit: ConversationSearchHit? {
    guard let currentHitIndex, hits.indices.contains(currentHitIndex) else { return nil }
    return hits[currentHitIndex]
  }

  func configure(
    dataStore: @escaping @MainActor () -> DataStore?,
    scope: Scope,
    onJumpToHit: @escaping @MainActor (ConversationSearchHit) async -> Bool
  ) {
    dataStoreProvider = dataStore
    self.scope = scope
    self.onJumpToHit = onJumpToHit
  }

  func updateScope(_ newScope: Scope) {
    scope = newScope
  }

  func activate() {
    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    if queryText.isEmpty, hits.isEmpty {
      highlight.clear()
    }
    isActive = true
  }

  func applyTransientHighlight(messageID: UUID, tokens: [String]) {
    guard !tokens.isEmpty else { return }
    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    highlight.update(
      tokens: tokens,
      matchingIDs: [messageID],
      focusedMessageID: messageID,
      pulse: true
    )
    guard transientHighlightDuration > .zero else { return }
    let duration = transientHighlightDuration
    transientHighlightTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: duration)
      guard let self, !Task.isCancelled, !isActive,
            highlight.focusedMessageID == messageID else { return }
      highlight.clear()
    }
  }

  func clearTransientHighlight() {
    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    if !isActive {
      highlight.clear()
    }
  }

  func updateQuery(_ newValue: String) {
    queryText = newValue
    inlineErrorMessage = nil

    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    searchTask?.cancel()
    jumpTask?.cancel()
    searchGeneration &+= 1
    let generation = searchGeneration

    let parsed = ChatSearchQuery(rawQuery: newValue)
    guard !parsed.isEmpty else {
      hits = []
      currentHitIndex = nil
      isSearching = false
      isJumping = false
      highlight.clear()
      return
    }

    isSearching = true
    let scope = scope
    let dataStore = dataStoreProvider()
    let debounce = debounceDuration

    searchTask = Task { @MainActor [weak self] in
      if debounce > .zero {
        try? await Task.sleep(for: debounce)
      }
      guard let self, !Task.isCancelled, generation == searchGeneration else { return }

      #if DEBUG
        await testBeforeSearchHook?()
        guard !Task.isCancelled, generation == searchGeneration else { return }
      #endif

      guard let scope, let dataStore else {
        isSearching = false
        hits = []
        currentHitIndex = nil
        highlight.clear()
        return
      }

      do {
        let fetchedHits: [ConversationSearchHit] = switch scope {
        case let .dm(radioID, contactID, _):
          try await dataStore.searchDirectMessages(
            radioID: radioID,
            contactID: contactID,
            query: parsed,
            limit: Self.defaultResultLimit
          )
        case let .channel(radioID, channelIndex, _):
          try await dataStore.searchChannelMessages(
            radioID: radioID,
            channelIndex: channelIndex,
            query: parsed,
            limit: Self.defaultResultLimit
          )
        case let .room(radioID, sessionID, _, _):
          try await dataStore.searchRoomMessages(
            radioID: radioID,
            sessionID: sessionID,
            query: parsed,
            limit: Self.defaultResultLimit
          )
        }

        guard !Task.isCancelled, generation == searchGeneration else { return }
        isSearching = false
        hits = fetchedHits

        if fetchedHits.isEmpty {
          currentHitIndex = nil
          highlight.clear()
          scheduleAnnouncement(L10n.Chats.Chats.Search.noMatches)
        } else {
          let matchingIDs = Set(fetchedHits.map(\.id))
          highlight.update(
            tokens: parsed.tokens,
            matchingIDs: matchingIDs,
            focusedMessageID: fetchedHits[0].id,
            pulse: false
          )
          await jumpToHit(at: 0, tokens: parsed.tokens, matchingIDs: matchingIDs, pulse: false)
        }
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, generation == searchGeneration else { return }
        isSearching = false
        hits = []
        currentHitIndex = nil
        highlight.clear()
        inlineErrorMessage = L10n.Chats.Chats.Search.error
        logger.error("Conversation search failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func stepOlder() {
    guard let currentHitIndex, currentHitIndex < hits.count - 1 else { return }
    selectHit(at: currentHitIndex + 1)
  }

  func stepNewer() {
    guard let currentHitIndex, currentHitIndex > 0 else { return }
    selectHit(at: currentHitIndex - 1)
  }

  func selectHit(at index: Int) {
    guard hits.indices.contains(index) else { return }
    let tokens = ChatSearchQuery(rawQuery: queryText).tokens
    let matchingIDs = Set(hits.map(\.id))
    jumpTask?.cancel()
    jumpTask = Task { @MainActor [weak self] in
      await self?.jumpToHit(at: index, tokens: tokens, matchingIDs: matchingIDs, pulse: true)
    }
  }

  func dismiss() {
    cancelTasks()
    searchGeneration &+= 1
    jumpGeneration &+= 1
    isActive = false
    queryText = ""
    hits = []
    currentHitIndex = nil
    isSearching = false
    isJumping = false
    isShowingResultsSheet = false
    inlineErrorMessage = nil
    highlight.clear()
  }

  func cancelTasks() {
    searchTask?.cancel()
    searchTask = nil
    jumpTask?.cancel()
    jumpTask = nil
    announcementTask?.cancel()
    announcementTask = nil
    transientHighlightTask?.cancel()
    transientHighlightTask = nil
  }

  private func jumpToHit(
    at index: Int,
    tokens: [String],
    matchingIDs: Set<UUID>,
    pulse: Bool
  ) async {
    guard hits.indices.contains(index) else { return }
    jumpGeneration &+= 1
    let generation = jumpGeneration
    let hit = hits[index]

    currentHitIndex = index
    inlineErrorMessage = nil
    isJumping = true
    highlight.update(
      tokens: tokens,
      matchingIDs: matchingIDs,
      focusedMessageID: hit.id,
      pulse: pulse
    )

    let succeeded = await (onJumpToHit?(hit) ?? false)
    guard !Task.isCancelled, generation == jumpGeneration else { return }
    isJumping = false

    if succeeded {
      scheduleAnnouncement(L10n.Chats.Chats.Search.matchPosition(index + 1, hits.count))
    } else {
      inlineErrorMessage = L10n.Chats.Chats.Search.messageUnavailable
      scheduleAnnouncement(L10n.Chats.Chats.Search.messageUnavailable)
    }
  }

  private func scheduleAnnouncement(_ message: String) {
    announcementTask?.cancel()
    announcementTask = Task { @MainActor in
      try? await Task.sleep(for: Self.announcementDebounceDuration)
      guard !Task.isCancelled else { return }
      AccessibilityNotification.Announcement(message).post()
    }
  }
}
