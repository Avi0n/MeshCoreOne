@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing

@Suite("Chat list pending navigation")
@MainActor
struct ChatListActionsPendingNavigationTests {
  @Test
  func `pending room authentication is copied into the host without selecting the room`() {
    let appState = AppState()
    let session = makeRoomSession()
    let auth = SessionBox()
    let actions = makeActions(
      appState: appState,
      roomToAuthenticate: Binding(get: { auth.session }, set: { auth.session = $0 })
    )

    appState.navigation.navigateToRoom(with: session)
    actions.consumePendingRoomAuthentication()

    #expect(auth.session == session)
    #expect(appState.navigation.pendingRoomAuthentication == nil)
    #expect(appState.navigation.chatsSelectedRoute == nil)
  }

  @Test
  func `deleteRoom while disconnected sets error and keeps room visible`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let session = makeRoomSession()
    try await appState.connectionManager.persistenceStore.saveRemoteNodeSessionDTO(session)
    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(
      dataStore: { appState.connectionManager.persistenceStore },
      currentRadioID: { session.radioID }
    ))
    await viewModel.requestConversationReload()?.value
    #expect(viewModel.allConversations.contains { $0.id == session.id })

    await #expect(throws: ChatConversationActions.DeleteError.self) {
      try await ChatConversationActions.leaveRoom(session, appState: appState)
    }

    let actions = ChatListActions(
      viewModel: viewModel,
      appState: appState,
      roomToDelete: .constant(nil),
      showRoomDeleteAlert: .constant(false),
      channelDeleteFailure: .constant(nil),
      showChannelDeleteFailed: .constant(false),
      roomToAuthenticate: .constant(nil),
      clearNavigationIfActive: { _ in }
    )
    await actions.deleteRoom(session)
    await viewModel.reloadTask?.value

    #expect(viewModel.errorMessage == ChatConversationActions.DeleteError.servicesUnavailable.errorDescription)
    #expect(viewModel.roomSessions.map(\.id) == [session.id])
    #expect(!viewModel.pendingRemovalIDs.contains(session.id))
    #expect(viewModel.allConversations.contains { $0.id == session.id })
  }

  private func makeActions(
    appState: AppState,
    roomToAuthenticate: Binding<RemoteNodeSessionDTO?> = .constant(nil)
  ) -> ChatListActions {
    ChatListActions(
      viewModel: ChatViewModel(),
      appState: appState,
      roomToDelete: .constant(nil),
      showRoomDeleteAlert: .constant(false),
      channelDeleteFailure: .constant(nil),
      showChannelDeleteFailed: .constant(false),
      roomToAuthenticate: roomToAuthenticate,
      clearNavigationIfActive: { _ in }
    )
  }

  private func makeRoomSession() -> RemoteNodeSessionDTO {
    RemoteNodeSessionDTO(
      id: UUID(),
      radioID: UUID(),
      publicKey: Data(repeating: 0xBB, count: ProtocolLimits.publicKeySize),
      name: "Room",
      role: .roomServer,
      isConnected: false
    )
  }
}

@MainActor
private final class SessionBox {
  var session: RemoteNodeSessionDTO?
}
