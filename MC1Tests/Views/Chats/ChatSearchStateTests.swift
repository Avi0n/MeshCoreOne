import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("ChatSearchState")
@MainActor
struct ChatSearchStateTests {
  private func createTestStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  private func makeDirectMessage(
    id: UUID = UUID(),
    radioID: UUID,
    contactID: UUID,
    text: String,
    timestamp: UInt32
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: text,
      timestamp: timestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: .incoming,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: false,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  @Test
  func `debounced query updates hits, steps older and newer with clamping, and clears on dismiss`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()

    let olderID = UUID()
    let newerID = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: olderID,
      radioID: radioID,
      contactID: contactID,
      text: "Older beacon hit",
      timestamp: 100
    ))
    try await store.saveMessage(makeDirectMessage(
      id: newerID,
      radioID: radioID,
      contactID: contactID,
      text: "Newer beacon hit",
      timestamp: 200
    ))

    var jumpedIDs: [UUID] = []
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onJumpToHit: { hit in
        jumpedIDs.append(hit.id)
        return true
      }
    )

    state.activate()
    #expect(state.isActive)

    state.updateQuery("beacon")
    await waitUntil { !state.isSearching && state.hits.count == 2 && !state.isJumping }

    #expect(state.hits.map(\.id) == [newerID, olderID])
    #expect(state.currentHitIndex == 0)
    #expect(state.canStepOlder)
    #expect(!state.canStepNewer)
    #expect(state.highlight.focusedMessageID == newerID)
    #expect(jumpedIDs == [newerID])

    state.stepOlder()
    await waitUntil { state.currentHitIndex == 1 && !state.isJumping }
    #expect(!state.canStepOlder)
    #expect(state.canStepNewer)
    #expect(state.highlight.focusedMessageID == olderID)
    #expect(jumpedIDs == [newerID, olderID])

    state.stepNewer()
    await waitUntil { state.currentHitIndex == 0 && !state.isJumping }
    #expect(state.highlight.focusedMessageID == newerID)

    state.dismiss()
    #expect(!state.isActive)
    #expect(state.hits.isEmpty)
    #expect(state.queryText.isEmpty)
    #expect(state.highlight.focusedMessageID == nil)
    #expect(state.highlight.tokens.isEmpty)
  }

  @Test
  func `newer query discards superseded in-flight search`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()

    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "alpha message",
      timestamp: 100
    ))
    let betaID = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: betaID,
      radioID: radioID,
      contactID: contactID,
      text: "beta message",
      timestamp: 200
    ))

    let gate = AsyncGate()
    var hookedOnce = false

    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onJumpToHit: { _ in true }
    )
    state.testBeforeSearchHook = {
      if !hookedOnce {
        hookedOnce = true
        await gate.wait()
      }
    }

    state.activate()
    state.updateQuery("alpha")
    await waitUntil { hookedOnce }

    state.updateQuery("beta")
    await gate.open()
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [betaID] }

    #expect(state.hits.map(\.id) == [betaID])
    #expect(state.highlight.focusedMessageID == betaID)
  }

  @Test
  func `unavailable jump target surfaces inline error message`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()

    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "orphan hit",
      timestamp: 100
    ))

    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onJumpToHit: { _ in false }
    )

    state.activate()
    state.updateQuery("orphan")
    await waitUntil { !state.isSearching && !state.isJumping && state.inlineErrorMessage != nil }

    #expect(state.inlineErrorMessage == L10n.Chats.Chats.Search.messageUnavailable)
  }

  @Test
  func `transient highlight pulses without activating find bar and auto-clears`() async {
    let state = ChatSearchState(
      debounceDuration: .zero,
      transientHighlightDuration: .milliseconds(50)
    )
    let messageID = UUID()

    state.applyTransientHighlight(messageID: messageID, tokens: ["beacon"])
    #expect(!state.isActive)
    #expect(state.highlight.focusedMessageID == messageID)
    #expect(state.highlight.matchingIDs == [messageID])
    #expect(state.highlight.tokens == ["beacon"])
    #expect(state.highlight.focusPulseToken == 1)

    await waitUntil { state.highlight.focusedMessageID == nil }
    #expect(state.highlight.tokens.isEmpty)
    #expect(state.highlight.matchingIDs.isEmpty)

    state.applyTransientHighlight(messageID: messageID, tokens: ["beacon"])
    #expect(state.highlight.focusedMessageID == messageID)
    state.activate()
    #expect(state.isActive)
    #expect(state.highlight.focusedMessageID == nil)
  }
}

private actor AsyncGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    pending.forEach { $0.resume() }
  }
}

@MainActor
private func waitUntil(
  timeout: Duration = .seconds(3),
  condition: @MainActor () -> Bool
) async {
  let deadline = ContinuousClock.now + timeout
  while !condition(), ContinuousClock.now < deadline {
    await Task.yield()
  }
}
