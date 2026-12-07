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
  private static let maxCancelledJumpRetries = 1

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
  @ObservationIgnored private var onLoadHit: (@MainActor (ConversationSearchHit) async -> TimelineJumpOutcome)?
  @ObservationIgnored private var onScrollToHit: (@MainActor (UUID) -> Void)?

  @ObservationIgnored private let debounceDuration: Duration
  @ObservationIgnored private let transientHighlightDuration: Duration
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  @ObservationIgnored private var jumpGeneration: UInt64 = 0
  @ObservationIgnored private var lastCommittedHitIndex: Int?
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
    guard !hits.isEmpty else { return false }
    guard let currentHitIndex else { return true }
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
    onLoadHit: @escaping @MainActor (ConversationSearchHit) async -> TimelineJumpOutcome,
    onScrollToHit: @escaping @MainActor (UUID) -> Void
  ) {
    dataStoreProvider = dataStore
    self.scope = scope
    self.onLoadHit = onLoadHit
    self.onScrollToHit = onScrollToHit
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
    guard newValue != queryText else { return }
    queryText = newValue
    inlineErrorMessage = nil

    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    searchTask?.cancel()
    searchTask = nil
    jumpTask?.cancel()
    jumpTask = nil
    searchGeneration &+= 1
    jumpGeneration &+= 1
    isJumping = false
    let generation = searchGeneration

    let parsed = ChatSearchQuery(rawQuery: newValue)
    guard !parsed.isEmpty else {
      hits = []
      currentHitIndex = nil
      lastCommittedHitIndex = nil
      isSearching = false
      highlight.clear()
      return
    }

    isSearching = true
    let scope = scope
    let dataStore = dataStoreProvider()
    let debounce = debounceDuration

    searchTask = Task { @MainActor [weak self] in
      defer {
        if let self, generation == searchGeneration {
          isSearching = false
        }
      }

      if debounce > .zero {
        try? await Task.sleep(for: debounce)
      }
      guard let self, !Task.isCancelled, generation == searchGeneration else { return }

      #if DEBUG
        await testBeforeSearchHook?()
        guard !Task.isCancelled, generation == searchGeneration else { return }
      #endif

      guard let scope, let dataStore else {
        hits = []
        currentHitIndex = nil
        lastCommittedHitIndex = nil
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
        currentHitIndex = nil
        lastCommittedHitIndex = nil

        if fetchedHits.isEmpty {
          highlight.clear()
          scheduleAnnouncement(L10n.Chats.Chats.Search.noMatches)
        } else {
          startJump(
            at: 0,
            tokens: parsed.tokens,
            matchingIDs: Set(fetchedHits.map(\.id)),
            pulse: false
          )
        }
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, generation == searchGeneration else { return }
        hits = []
        currentHitIndex = nil
        lastCommittedHitIndex = nil
        highlight.clear()
        inlineErrorMessage = L10n.Chats.Chats.Search.error
        logger.error("Conversation search failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func stepOlder() {
    guard !hits.isEmpty else { return }
    let nextIndex = currentHitIndex.map { $0 + 1 } ?? 0
    guard hits.indices.contains(nextIndex) else { return }
    selectHit(at: nextIndex)
  }

  func stepNewer() {
    guard let currentHitIndex, currentHitIndex > 0 else { return }
    selectHit(at: currentHitIndex - 1)
  }

  func selectHit(at index: Int) {
    guard hits.indices.contains(index) else { return }
    let tokens = ChatSearchQuery(rawQuery: queryText).tokens
    let matchingIDs = Set(hits.map(\.id))
    startJump(at: index, tokens: tokens, matchingIDs: matchingIDs, pulse: true)
  }

  func dismiss() {
    cancelTasks()
    isActive = false
    queryText = ""
    hits = []
    currentHitIndex = nil
    lastCommittedHitIndex = nil
    isShowingResultsSheet = false
    inlineErrorMessage = nil
    highlight.clear()
  }

  func cancelTasks() {
    searchGeneration &+= 1
    jumpGeneration &+= 1
    searchTask?.cancel()
    searchTask = nil
    jumpTask?.cancel()
    jumpTask = nil
    announcementTask?.cancel()
    announcementTask = nil
    transientHighlightTask?.cancel()
    transientHighlightTask = nil
    isSearching = false
    isJumping = false
  }

  private func startJump(
    at index: Int,
    tokens: [String],
    matchingIDs: Set<UUID>,
    pulse: Bool,
    preservingInlineError: String? = nil
  ) {
    guard hits.indices.contains(index) else { return }
    jumpTask?.cancel()
    jumpGeneration &+= 1
    let generation = jumpGeneration
    let hit = hits[index]

    currentHitIndex = index
    inlineErrorMessage = preservingInlineError
    isJumping = true
    highlight.update(
      tokens: tokens,
      matchingIDs: matchingIDs,
      focusedMessageID: hit.id,
      pulse: pulse
    )

    jumpTask = Task { @MainActor [weak self] in
      await self?.executeJump(
        hit: hit,
        index: index,
        generation: generation,
        tokens: tokens,
        pulse: pulse
      )
    }
  }

  private func executeJump(
    hit: ConversationSearchHit,
    index: Int,
    generation: UInt64,
    tokens: [String],
    pulse: Bool
  ) async {
    defer {
      if generation == jumpGeneration {
        isJumping = false
      }
    }

    let outcome = await loadHitWithRetry(hit, generation: generation)
    guard !Task.isCancelled, generation == jumpGeneration else { return }

    switch outcome {
    case .loaded:
      lastCommittedHitIndex = index
      onScrollToHit?(hit.id)
      scheduleAnnouncement(L10n.Chats.Chats.Search.matchPosition(index + 1, hits.count))

    case .messageNotFound:
      handleMissingHit(hit, at: index, tokens: tokens, pulse: pulse)

    case .cancelled:
      restoreCommittedHit(tokens: tokens)

    case .failed:
      restoreCommittedHit(tokens: tokens)
      inlineErrorMessage = L10n.Chats.Chats.Search.error
    }
  }

  private func loadHitWithRetry(
    _ hit: ConversationSearchHit,
    generation: UInt64
  ) async -> TimelineJumpOutcome {
    guard let onLoadHit else { return .failed }
    var outcome = await onLoadHit(hit)
    var retries = 0
    while outcome == .cancelled,
          retries < Self.maxCancelledJumpRetries,
          !Task.isCancelled,
          generation == jumpGeneration {
      retries += 1
      await Task.yield()
      guard !Task.isCancelled, generation == jumpGeneration else { return .cancelled }
      outcome = await onLoadHit(hit)
    }
    return outcome
  }

  private func handleMissingHit(
    _ hit: ConversationSearchHit,
    at index: Int,
    tokens: [String],
    pulse: Bool
  ) {
    let errorCopy = L10n.Chats.Chats.Search.messageUnavailable
    inlineErrorMessage = errorCopy
    scheduleAnnouncement(errorCopy)

    if let removedIndex = hits.firstIndex(where: { $0.id == hit.id }) {
      hits.remove(at: removedIndex)
      if let committed = lastCommittedHitIndex {
        if committed == removedIndex {
          lastCommittedHitIndex = nil
        } else if committed > removedIndex {
          lastCommittedHitIndex = committed - 1
        }
      }
    }

    guard !hits.isEmpty else {
      currentHitIndex = nil
      lastCommittedHitIndex = nil
      highlight.clear()
      return
    }

    if let committed = lastCommittedHitIndex, hits.indices.contains(committed) {
      restoreCommittedHit(tokens: tokens)
    } else {
      let fallbackIndex = min(index, hits.count - 1)
      startJump(
        at: fallbackIndex,
        tokens: tokens,
        matchingIDs: Set(hits.map(\.id)),
        pulse: pulse,
        preservingInlineError: errorCopy
      )
    }
  }

  private func restoreCommittedHit(tokens: [String]) {
    if let committed = lastCommittedHitIndex, hits.indices.contains(committed) {
      currentHitIndex = committed
      highlight.update(
        tokens: tokens,
        matchingIDs: Set(hits.map(\.id)),
        focusedMessageID: hits[committed].id,
        pulse: false
      )
    } else {
      currentHitIndex = nil
      highlight.clear()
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
