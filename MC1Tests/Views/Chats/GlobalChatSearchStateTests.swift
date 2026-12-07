import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("GlobalChatSearchState")
@MainActor
struct GlobalChatSearchStateTests {
  private func makeStore() throws -> PersistenceStore {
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

  private func makeChannelMessage(
    id: UUID = UUID(),
    radioID: UUID,
    channelIndex: UInt8,
    text: String,
    timestamp: UInt32
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: nil,
      channelIndex: channelIndex,
      text: text,
      timestamp: timestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: .incoming,
      status: .sent,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: "Alice",
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  @Test
  func `scope switching filters global search results across DM channel and room`() async throws {
    let store = try makeStore()
    let radioID = UUID()

    let contact = ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0x01, count: 32),
      name: "Alice",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
    let channel = ChannelDTO(
      id: UUID(),
      radioID: radioID,
      index: 1,
      name: "Ops",
      secret: Data(repeating: 0x22, count: 16),
      isEnabled: true,
      lastMessageDate: nil,
      unreadCount: 0
    )
    let room = RemoteNodeSessionDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0x33, count: 32),
      name: "Ops Room",
      role: .roomServer,
      isConnected: false,
      lastConnectedDate: nil,
      unreadCount: 0
    )
    try await store.saveContact(contact)
    try await store.saveChannel(channel)
    try await store.saveRemoteNodeSessionDTO(room)

    let dmID = UUID()
    let channelID = UUID()
    let roomMsgID = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: dmID,
      radioID: radioID,
      contactID: contact.id,
      text: "Trailhead check",
      timestamp: 100
    ))
    try await store.saveMessage(makeChannelMessage(
      id: channelID,
      radioID: radioID,
      channelIndex: channel.index,
      text: "Trailhead open",
      timestamp: 200
    ))
    try await store.saveRoomMessage(RoomMessageDTO(
      id: roomMsgID,
      sessionID: room.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Scout",
      text: "Trailhead busy",
      timestamp: 300
    ))

    let state = GlobalChatSearchState(debounceDuration: .zero, singleCharacterDebounceDuration: .zero)
    state.configure(dataStore: { store }, currentRadioID: { radioID })

    state.updateSearch(queryText: "trailhead", filter: .all)
    await waitUntil { !state.isSearching && state.hits.count == 3 }
    #expect(state.hits.map(\.id) == [roomMsgID, channelID, dmID])

    state.updateSearch(queryText: "trailhead", filter: .directMessages)
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [dmID] }
    #expect(state.hits.map(\.id) == [dmID])

    state.updateSearch(queryText: "trailhead", filter: .channels)
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [channelID] }
    #expect(state.hits.map(\.id) == [channelID])

    state.updateSearch(queryText: "trailhead", filter: .rooms)
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [roomMsgID] }
    #expect(state.hits.map(\.id) == [roomMsgID])
  }

  @Test
  func `newer query discards superseded search and radio switch resets and re-queries`() async throws {
    let store = try makeStore()
    let radioA = UUID()
    let radioB = UUID()

    let contactA = ContactDTO(
      id: UUID(),
      radioID: radioA,
      publicKey: Data(repeating: 0x10, count: 32),
      name: "AliceA",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
    let contactB = ContactDTO(
      id: UUID(),
      radioID: radioB,
      publicKey: Data(repeating: 0x20, count: 32),
      name: "BobB",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
    try await store.saveContact(contactA)
    try await store.saveContact(contactB)

    let alphaAID = UUID()
    let betaAID = UUID()
    let betaBID = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: alphaAID,
      radioID: radioA,
      contactID: contactA.id,
      text: "alpha radioA",
      timestamp: 100
    ))
    try await store.saveMessage(makeDirectMessage(
      id: betaAID,
      radioID: radioA,
      contactID: contactA.id,
      text: "beta radioA",
      timestamp: 200
    ))
    try await store.saveMessage(makeDirectMessage(
      id: betaBID,
      radioID: radioB,
      contactID: contactB.id,
      text: "beta radioB",
      timestamp: 300
    ))

    var activeRadioID: UUID? = radioA
    let gate = AsyncGate()
    var hookedOnce = false

    let state = GlobalChatSearchState(debounceDuration: .zero, singleCharacterDebounceDuration: .zero)
    state.configure(dataStore: { store }, currentRadioID: { activeRadioID })
    state.testBeforeSearchHook = {
      if !hookedOnce {
        hookedOnce = true
        await gate.wait()
      }
    }

    state.updateSearch(queryText: "alpha", filter: .all)
    await waitUntil { hookedOnce }

    state.updateSearch(queryText: "beta", filter: .all)
    await gate.open()
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [betaAID] }
    #expect(state.hits.map(\.id) == [betaAID])

    activeRadioID = radioB
    state.handleRadioChanged()
    #expect(state.hits.isEmpty)
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [betaBID] }
    #expect(state.hits.map(\.id) == [betaBID])

    activeRadioID = nil
    state.handleRadioChanged()
    #expect(state.hits.isEmpty)
    #expect(!state.isSearching)
  }

  @Test
  func `retry re-runs the last query and filter when the store becomes available`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contact = ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0x44, count: 32),
      name: "RetryFriend",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
    try await store.saveContact(contact)

    let hitID = UUID()
    try await store.saveMessage(makeDirectMessage(
      id: hitID,
      radioID: radioID,
      contactID: contact.id,
      text: "Retry beacon hit",
      timestamp: 100
    ))

    var availableStore: DataStore?
    let state = GlobalChatSearchState(debounceDuration: .zero, singleCharacterDebounceDuration: .zero)
    state.configure(dataStore: { availableStore }, currentRadioID: { radioID })

    state.updateSearch(queryText: "Retry", filter: .directMessages)
    await waitUntil { !state.isSearching }
    #expect(state.hits.isEmpty)

    availableStore = store
    state.retry()
    await waitUntil { !state.isSearching && state.hits.map(\.id) == [hitID] }
    #expect(state.hits.map(\.id) == [hitID])
  }

  @Test
  func `radio switch mid-flight clears isSearching when superseded task finishes`() async throws {
    let store = try makeStore()
    let radioA = UUID()
    var activeRadioID: UUID? = radioA
    let gate = AsyncGate()
    var entered = false

    let state = GlobalChatSearchState(debounceDuration: .zero, singleCharacterDebounceDuration: .zero)
    state.configure(dataStore: { store }, currentRadioID: { activeRadioID })
    state.testBeforeSearchHook = {
      entered = true
      await gate.wait()
    }

    state.updateSearch(queryText: "beacon", filter: .all)
    await waitUntil { entered && state.isSearching }

    activeRadioID = nil
    state.handleRadioChanged()
    #expect(!state.isSearching)

    await gate.open()
    await Task.yield()
    #expect(!state.isSearching)
    #expect(state.hits.isEmpty)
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
