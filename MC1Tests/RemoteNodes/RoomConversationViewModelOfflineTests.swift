import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import Testing

@Suite("RoomConversationViewModel offline load")
@MainActor
struct RoomConversationViewModelOfflineTests {
  private func makeStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  @Test
  func `loadMessages falls back to dataStore when roomServerService is nil`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let session = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0xCC, count: 32),
      name: "Offline Room",
      role: .roomServer,
      isConnected: false
    )
    try await store.saveRemoteNodeSessionDTO(session)

    let messageID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO(
      id: messageID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Saved offline message",
      timestamp: 1_700_000_000,
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))

    let viewModel = RoomConversationViewModel()
    viewModel.configure(
      roomServerService: { nil },
      dataStore: { store },
      syncCoordinator: { nil },
      notificationService: { nil }
    )

    await viewModel.loadMessages(for: session)

    #expect(viewModel.hasLoadedOnce)
    #expect(!viewModel.isLoading)
    #expect(!viewModel.lastLoadFailed)
    #expect(viewModel.messages.map(\.id) == [messageID])
    #expect(viewModel.tiledRows.map(\.id) == [messageID])
  }

  @Test
  func `ensureMessagesLoaded coalesces with in-flight load while concurrent loadMessages queues one trailing reload`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let session = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0xDD, count: 32),
      name: "Coalesce Room",
      role: .roomServer,
      isConnected: false
    )
    try await store.saveRemoteNodeSessionDTO(session)

    let initialID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO(
      id: initialID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Bob",
      text: "Initial message",
      timestamp: 1_700_000_010,
      createdAt: Date(timeIntervalSince1970: 1_700_000_010),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))

    let viewModel = RoomConversationViewModel()
    viewModel.configure(
      roomServerService: { nil },
      dataStore: { store },
      syncCoordinator: { nil },
      notificationService: { nil }
    )

    var fetchCount = 0
    var firstFetchStarted = false
    var fetchGate: CheckedContinuation<Void, Never>?
    viewModel.testBeforeFetchHook = {
      fetchCount += 1
      if !firstFetchStarted {
        firstFetchStarted = true
        await withCheckedContinuation { continuation in
          fetchGate = continuation
        }
      }
    }

    let firstTask = Task { @MainActor in
      await viewModel.loadMessages(for: session)
    }
    while fetchGate == nil {
      await Task.yield()
    }

    // Search ensureMessagesLoaded joins the in-flight load without bumping fetchCount.
    let ensuredTask = Task { @MainActor in
      await viewModel.ensureMessagesLoaded(for: session)
    }
    await Task.yield()
    #expect(fetchCount == 1)

    fetchGate?.resume()
    await firstTask.value
    await ensuredTask.value
    #expect(fetchCount == 1)
    #expect(viewModel.messages.map(\.id) == [initialID])

    // Concurrent loadMessages during post-fetch bookkeeping queues one trailing pass.
    let followUpID = UUID()
    var bookkeepingGate: CheckedContinuation<Void, Never>?
    viewModel.testAfterFetchBookkeepingHook = {
      if bookkeepingGate == nil, fetchCount == 2 {
        await withCheckedContinuation { continuation in
          bookkeepingGate = continuation
        }
      }
    }

    let initialReloadTask = Task { @MainActor in
      await viewModel.loadMessages(for: session)
    }
    while bookkeepingGate == nil {
      await Task.yield()
    }

    try await store.saveRoomMessage(RoomMessageDTO(
      id: followUpID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Bob",
      text: "Trailing status update",
      timestamp: 1_700_000_020,
      createdAt: Date(timeIntervalSince1970: 1_700_000_020),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    let updatedSession = RemoteNodeSessionDTO(
      id: session.id,
      radioID: session.radioID,
      publicKey: session.publicKey,
      name: session.name,
      role: session.role,
      isConnected: true
    )
    let concurrentReloadTask = Task { @MainActor in
      await viewModel.loadMessages(for: updatedSession)
    }
    await Task.yield()

    bookkeepingGate?.resume()
    await initialReloadTask.value
    await concurrentReloadTask.value

    #expect(fetchCount == 3)
    #expect(viewModel.hasLoadedOnce)
    #expect(!viewModel.isLoading)
    #expect(!viewModel.lastLoadFailed)
    #expect(viewModel.session?.isConnected == true)
    #expect(viewModel.messages.map(\.id) == [initialID, followUpID])
  }

  @Test
  func `lastLoadFailed distinguishes fetch errors from bookkeeping errors on empty and non-empty rooms`() async throws {
    struct SimulatedError: Error {}

    let store = try makeStore()
    let radioID = UUID()
    let session = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0xEE, count: 32),
      name: "Error Isolation Room",
      role: .roomServer,
      isConnected: false
    )
    try await store.saveRemoteNodeSessionDTO(session)

    let viewModel = RoomConversationViewModel()
    viewModel.configure(
      roomServerService: { nil },
      dataStore: { store },
      syncCoordinator: { nil },
      notificationService: { nil }
    )

    // Bookkeeping failure on an empty room must NOT set lastLoadFailed.
    viewModel.testAfterFetchBookkeepingHook = { throw SimulatedError() }
    await viewModel.loadMessages(for: session)
    #expect(viewModel.hasLoadedOnce)
    #expect(!viewModel.lastLoadFailed)
    #expect(viewModel.errorMessage != nil)
    viewModel.testAfterFetchBookkeepingHook = nil

    // Fetch failure on an empty room sets lastLoadFailed = true, then retry clears it.
    viewModel.testBeforeFetchHook = { throw SimulatedError() }
    await viewModel.loadMessages(for: session)
    #expect(viewModel.lastLoadFailed)
    #expect(viewModel.errorMessage != nil)

    let savedID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO(
      id: savedID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Recovered",
      timestamp: 1_700_000_030,
      createdAt: Date(timeIntervalSince1970: 1_700_000_030),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    viewModel.testBeforeFetchHook = nil
    await viewModel.loadMessages(for: session)
    #expect(!viewModel.lastLoadFailed)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.messages.map(\.id) == [savedID])

    // Fetch failure on a non-empty room MUST still set lastLoadFailed = true.
    viewModel.testBeforeFetchHook = { throw SimulatedError() }
    await viewModel.loadMessages(for: session)
    #expect(viewModel.lastLoadFailed)
    #expect(viewModel.messages.map(\.id) == [savedID])
  }

  @Test
  func `reloadPrunedMessages updates messages and tiledRows without clearing unreadCount`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)
    let session = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0xCD, count: 32),
      name: "Prune Room",
      role: .roomServer,
      isConnected: false,
      unreadCount: 2
    )
    try await store.saveRemoteNodeSessionDTO(session)

    let expiredID = UUID()
    let survivingID1 = UUID()
    let survivingID2 = UUID()
    try await store.saveRoomMessage(RoomMessageDTO(
      id: expiredID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Expired post",
      timestamp: UInt32(cutoff.addingTimeInterval(-120).timeIntervalSince1970),
      createdAt: cutoff.addingTimeInterval(-120),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    try await store.saveRoomMessage(RoomMessageDTO(
      id: survivingID1,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Surviving post 1",
      timestamp: UInt32(now.addingTimeInterval(-60).timeIntervalSince1970),
      createdAt: now.addingTimeInterval(-60),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    try await store.saveRoomMessage(RoomMessageDTO(
      id: survivingID2,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Surviving post 2",
      timestamp: UInt32(now.timeIntervalSince1970),
      createdAt: now,
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))

    let viewModel = RoomConversationViewModel()
    viewModel.configure(
      roomServerService: { nil },
      dataStore: { store },
      syncCoordinator: { nil },
      notificationService: { nil }
    )

    await viewModel.loadMessages(for: session)
    #expect(viewModel.messages.count == 3)

    _ = try await store.pruneMessagesOlderThan(cutoff)
    await viewModel.reloadPrunedMessages(for: session)

    #expect(viewModel.messages.map(\.id) == [survivingID1, survivingID2])
    #expect(viewModel.tiledRows.map(\.id) == [survivingID1, survivingID2])
    let sessionAfterPartial = try #require(await store.fetchRemoteNodeSession(id: session.id))
    #expect(sessionAfterPartial.unreadCount == 2)

    _ = try await store.pruneMessagesOlderThan(now.addingTimeInterval(60))
    await viewModel.reloadPrunedMessages(for: session)
    #expect(viewModel.messages.isEmpty)
    #expect(viewModel.tiledRows.isEmpty)
  }

  @Test
  func `reloadPrunedMessages connected branch updates messages and tiledRows without clearing unreadCount`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)
    let session = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0xCE, count: 32),
      name: "Connected Prune Room",
      role: .roomServer,
      isConnected: true,
      unreadCount: 2
    )
    try await store.saveRemoteNodeSessionDTO(session)

    let expiredID = UUID()
    let survivingID1 = UUID()
    let survivingID2 = UUID()
    try await store.saveRoomMessage(RoomMessageDTO(
      id: expiredID,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Expired post",
      timestamp: UInt32(cutoff.addingTimeInterval(-120).timeIntervalSince1970),
      createdAt: cutoff.addingTimeInterval(-120),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    try await store.saveRoomMessage(RoomMessageDTO(
      id: survivingID1,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Surviving post 1",
      timestamp: UInt32(now.addingTimeInterval(-60).timeIntervalSince1970),
      createdAt: now.addingTimeInterval(-60),
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))
    try await store.saveRoomMessage(RoomMessageDTO(
      id: survivingID2,
      sessionID: session.id,
      authorKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD]),
      authorName: "Alice",
      text: "Surviving post 2",
      timestamp: UInt32(now.timeIntervalSince1970),
      createdAt: now,
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    ))

    let services = ServiceContainer(
      session: MeshCoreSession(transport: MockTransport()),
      dataStore: store,
      radioID: radioID
    )
    let viewModel = RoomConversationViewModel()
    viewModel.configure(
      roomServerService: { services.roomServerService },
      dataStore: { store },
      syncCoordinator: { nil },
      notificationService: { nil }
    )

    _ = try await store.pruneMessagesOlderThan(cutoff)
    await viewModel.reloadPrunedMessages(for: session)

    #expect(viewModel.messages.map(\.id) == [survivingID1, survivingID2])
    #expect(viewModel.tiledRows.map(\.id) == [survivingID1, survivingID2])
    let sessionAfter = try #require(await store.fetchRemoteNodeSession(id: session.id))
    #expect(sessionAfter.unreadCount == 2)
  }
}
