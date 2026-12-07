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

    var scrolledIDs: [UUID] = []
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { _ in .loaded },
      onScrollToHit: { id in scrolledIDs.append(id) }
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
    #expect(scrolledIDs == [newerID])

    state.stepOlder()
    await waitUntil { state.currentHitIndex == 1 && !state.isJumping }
    #expect(!state.canStepOlder)
    #expect(state.canStepNewer)
    #expect(state.highlight.focusedMessageID == olderID)
    #expect(scrolledIDs == [newerID, olderID])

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
      onLoadHit: { _ in .loaded },
      onScrollToHit: { _ in }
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
      onLoadHit: { _ in .messageNotFound },
      onScrollToHit: { _ in }
    )

    state.activate()
    state.updateQuery("orphan")
    await waitUntil { !state.isSearching && !state.isJumping && state.inlineErrorMessage != nil }

    #expect(state.inlineErrorMessage == L10n.Chats.Chats.Search.messageUnavailable)
    #expect(state.hits.isEmpty)
  }

  @Test
  func `mid-jump query edit yielding zero hits clears isJumping and cancelTasks resets flags`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()
    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "beacon alpha",
      timestamp: 100
    ))

    let jumpGate = AsyncGate()
    var enteredJump = false
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { _ in
        enteredJump = true
        await jumpGate.wait()
        return .loaded
      },
      onScrollToHit: { _ in }
    )

    state.activate()
    state.updateQuery("beacon")
    await waitUntil { enteredJump && state.isJumping }

    state.updateQuery("nomatchword")
    await waitUntil { !state.isSearching }
    #expect(!state.isJumping)
    #expect(state.hits.isEmpty)

    await jumpGate.open()
    await Task.yield()
    #expect(!state.isJumping)

    let secondGate = AsyncGate()
    var enteredSecondSearch = false
    state.testBeforeSearchHook = {
      enteredSecondSearch = true
      await secondGate.wait()
    }
    state.updateQuery("beacon")
    await waitUntil { enteredSecondSearch && state.isSearching }
    state.cancelTasks()
    #expect(!state.isSearching)
    #expect(!state.isJumping)
    await secondGate.open()
  }

  @Test
  func `redundant updateQuery is a no-op and rapid stepping never scrolls cancelled hits`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()
    var ids: [UUID] = []
    for index in 1...4 {
      let id = UUID()
      ids.append(id)
      try await store.saveMessage(makeDirectMessage(
        id: id,
        radioID: radioID,
        contactID: contactID,
        text: "ping \(index)",
        timestamp: UInt32(index * 100)
      ))
    }

    var searchCalls = 0
    var loadCount = 0
    let stepGate = AsyncGate()
    var scrolledIDs: [UUID] = []
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { _ in
        loadCount += 1
        if loadCount >= 2 {
          await stepGate.wait()
        }
        return .loaded
      },
      onScrollToHit: { scrolledIDs.append($0) }
    )
    state.testBeforeSearchHook = { searchCalls += 1 }

    state.activate()
    state.updateQuery("ping")
    await waitUntil { !state.isSearching && !state.isJumping && scrolledIDs == [ids[3]] }
    #expect(searchCalls == 1)

    state.updateQuery("ping")
    await Task.yield()
    #expect(searchCalls == 1)

    state.stepOlder()
    state.stepOlder()
    state.stepOlder()
    #expect(state.currentHitIndex == 3)
    await stepGate.open()
    await waitUntil { !state.isJumping && scrolledIDs.count == 2 }

    #expect(scrolledIDs == [ids[3], ids[0]])
    #expect(state.highlight.focusedMessageID == ids[0])
  }

  @Test
  func `messageNotFound prunes hit, cancelled retries once, and failed rolls back with error`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()
    let id1 = UUID()
    let id2 = UUID()
    let id3 = UUID()
    try await store.saveMessage(makeDirectMessage(id: id1, radioID: radioID, contactID: contactID, text: "hit 1", timestamp: 100))
    try await store.saveMessage(makeDirectMessage(id: id2, radioID: radioID, contactID: contactID, text: "hit 2", timestamp: 200))
    try await store.saveMessage(makeDirectMessage(id: id3, radioID: radioID, contactID: contactID, text: "hit 3", timestamp: 300))

    var outcomeByID: [UUID: [TimelineJumpOutcome]] = [
      id3: [.loaded],
      id2: [.messageNotFound],
      id1: [.cancelled, .loaded]
    ]
    var scrolledIDs: [UUID] = []
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { hit in
        var queue = outcomeByID[hit.id] ?? [.loaded]
        let next = queue.isEmpty ? .loaded : queue.removeFirst()
        outcomeByID[hit.id] = queue
        return next
      },
      onScrollToHit: { scrolledIDs.append($0) }
    )

    state.activate()
    state.updateQuery("hit")
    await waitUntil { !state.isSearching && !state.isJumping && scrolledIDs == [id3] }

    state.stepOlder()
    await waitUntil { !state.isJumping && state.hits.map(\.id) == [id3, id1] }
    #expect(state.currentHitIndex == 0)
    #expect(state.inlineErrorMessage == L10n.Chats.Chats.Search.messageUnavailable)

    state.stepOlder()
    await waitUntil { !state.isJumping && scrolledIDs == [id3, id1] }
    #expect(state.currentHitIndex == 1)
    #expect(state.inlineErrorMessage == nil)

    outcomeByID[id3] = [.failed]
    state.stepNewer()
    await waitUntil { !state.isJumping && state.inlineErrorMessage != nil }
    #expect(state.currentHitIndex == 1)
    #expect(state.highlight.focusedMessageID == id1)
    #expect(state.inlineErrorMessage == L10n.Chats.Chats.Search.error)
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

  @Test
  func `initial missing hit auto-jumps to next hit preserving unavailable caption and exhausted cancel leaves nil index steppable`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()
    let id2 = UUID()
    let id1 = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: id2,
      radioID: radioID,
      contactID: contactID,
      text: "alpha newer",
      timestamp: 200
    ))
    try await store.saveMessage(makeDirectMessage(
      id: id1,
      radioID: radioID,
      contactID: contactID,
      text: "alpha older",
      timestamp: 100
    ))

    var outcomeByID: [UUID: [TimelineJumpOutcome]] = [
      id2: [.messageNotFound],
      id1: [.loaded]
    ]
    var scrolledIDs: [UUID] = []
    let state = ChatSearchState(debounceDuration: .zero)
    state.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { hit in
        var queue = outcomeByID[hit.id] ?? [.loaded]
        let next = queue.isEmpty ? .loaded : queue.removeFirst()
        outcomeByID[hit.id] = queue
        return next
      },
      onScrollToHit: { scrolledIDs.append($0) }
    )

    state.activate()
    state.updateQuery("alpha")
    await waitUntil { !state.isSearching && !state.isJumping && scrolledIDs == [id1] }
    #expect(state.hits.map(\.id) == [id1])
    #expect(state.currentHitIndex == 0)
    #expect(state.inlineErrorMessage == L10n.Chats.Chats.Search.messageUnavailable)

    // Exhausting cancelled retries on hit 0 leaves currentHitIndex nil while keeping stepOlder enabled.
    let cancelState = ChatSearchState(debounceDuration: .zero)
    var attempts = 0
    scrolledIDs.removeAll()
    cancelState.configure(
      dataStore: { store },
      scope: .dm(radioID: radioID, contactID: contactID, title: "Alice"),
      onLoadHit: { hit in
        attempts += 1
        return hit.id == id2 && attempts <= 2 ? .cancelled : .loaded
      },
      onScrollToHit: { scrolledIDs.append($0) }
    )

    cancelState.activate()
    cancelState.updateQuery("alpha")
    await waitUntil { !cancelState.isSearching && !cancelState.isJumping && attempts == 2 }
    #expect(cancelState.currentHitIndex == nil)
    #expect(cancelState.canStepOlder)
    #expect(cancelState.inlineErrorMessage == nil)

    cancelState.stepOlder()
    await waitUntil { !cancelState.isJumping && scrolledIDs == [id2] }
    #expect(cancelState.currentHitIndex == 0)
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
