import Foundation
@testable import MC1
@testable import MC1Services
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
    #expect(viewModel.messages.map(\.id) == [messageID])
    #expect(viewModel.tiledRows.map(\.id) == [messageID])
  }
}
