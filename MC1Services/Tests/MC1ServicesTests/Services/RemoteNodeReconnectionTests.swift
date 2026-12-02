import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("RemoteNodeService link reconnection coordination", .timeLimit(.minutes(1)))
struct RemoteNodeReconnectionTests {
  private static func uniquePublicKey() -> Data {
    let first = UUID().uuid
    let second = UUID().uuid
    return withUnsafeBytes(of: first) { Data($0) } + withUnsafeBytes(of: second) { Data($0) }
  }

  private static func makeRoomSession(
    radioID: UUID,
    isConnected: Bool = false,
    permissionLevel: RoomPermissionLevel = .admin
  ) -> RemoteNodeSessionDTO {
    RemoteNodeSessionDTO.testSession(
      radioID: radioID,
      publicKey: uniquePublicKey(),
      role: .roomServer,
      isConnected: isConnected,
      permissionLevel: permissionLevel
    )
  }

  @Test
  func `skips sessions that are already connected`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let keychain = KeychainService()
    let connectedRoom = Self.makeRoomSession(radioID: radioID, isConnected: true, permissionLevel: .admin)
    try await store.saveRemoteNodeSessionDTO(connectedRoom)

    let session = MockMeshCoreSession()
    let service = RemoteNodeService(session: session, dataStore: store, keychainService: keychain)

    await service.handleLinkReconnection(radioID: radioID, sessionIDs: [connectedRoom.id])

    #expect(await session.loginInvocations.isEmpty)
    let saved = try #require(try await store.fetchRemoteNodeSession(id: connectedRoom.id))
    #expect(saved.isConnected)
    #expect(saved.permissionLevel == .admin)
    await service.retire()
  }

  @Test
  func `interactive login without stored password prevents background reconnection from disconnecting`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let keychain = KeychainService()
    let room = Self.makeRoomSession(radioID: radioID, isConnected: false, permissionLevel: .admin)
    try await store.saveRemoteNodeSessionDTO(room)

    let session = MockMeshCoreSession()
    let prefix = Data(room.publicKey.prefix(6))
    await session.setStubbedLoginResults([
      .success(LoginExchangeResult(
        info: LoginInfo(permissions: 0, isAdmin: true, publicKeyPrefix: prefix),
        mayAnswerEarlierLogin: false
      ))
    ])
    let service = RemoteNodeService(session: session, dataStore: store, keychainService: keychain)

    let interactive = try await service.login(sessionID: room.id, password: "ephemeral-pw", priority: .interactive)
    #expect(interactive.isAdmin)

    await service.handleLinkReconnection(radioID: radioID, sessionIDs: [room.id])

    #expect(await session.loginInvocations.count == 1)
    let saved = try #require(try await store.fetchRemoteNodeSession(id: room.id))
    #expect(saved.isConnected)
    #expect(saved.permissionLevel == .admin)
    await service.retire()
  }

  @Test
  func `overlapping interactive login supersedes in-flight background reconnection`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let keychain = KeychainService()
    let room = Self.makeRoomSession(radioID: radioID, isConnected: false, permissionLevel: .admin)
    try await store.saveRemoteNodeSessionDTO(room)
    try await keychain.storePassword("guest-pwd", forNodeKey: room.publicKey)

    let session = MockMeshCoreSession()
    let prefix = Data(room.publicKey.prefix(6))
    let holdBackground = ReconnectGate()
    await session.setStubbedLoginResults([
      .success(LoginExchangeResult(
        info: LoginInfo(permissions: 0, isAdmin: true, publicKeyPrefix: prefix),
        mayAnswerEarlierLogin: false
      )),
      .success(LoginExchangeResult(
        info: LoginInfo(permissions: 0, isAdmin: false, publicKeyPrefix: prefix),
        mayAnswerEarlierLogin: false
      ))
    ])
    let service = RemoteNodeService(session: session, dataStore: store, keychainService: keychain)
    let stream = service.events()
    let events = Task {
      var collected: [RemoteNodeEvent] = []
      for await event in stream {
        collected.append(event)
      }
      return collected
    }

    await session.setSendLoginHold { await holdBackground.wait() }
    let reconnectTask = Task {
      await service.handleLinkReconnection(radioID: radioID, sessionIDs: [room.id])
    }
    try await waitUntil("background reconnection login started") {
      await session.loginInvocations.count == 1
    }

    await session.setSendLoginHold(nil)
    _ = try await service.login(sessionID: room.id, password: "admin-pw", priority: .interactive)

    await holdBackground.release()
    await reconnectTask.value
    try? await keychain.deletePassword(forNodeKey: room.publicKey)
    await service.retire()
    service.finishEvents()

    let saved = try #require(try await store.fetchRemoteNodeSession(id: room.id))
    #expect(saved.isConnected)
    #expect(saved.permissionLevel == .admin)

    let emitted = await events.value
    #expect(emitted.contains { event in
      if case let .sessionStateChanged(id, isConnected) = event {
        return id == room.id && !isConnected
      }
      return false
    } == false)
  }

  @Test
  func `logout during background reconnection prevents reviving logged-out session`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let keychain = KeychainService()
    let room = Self.makeRoomSession(radioID: radioID, isConnected: false, permissionLevel: .admin)
    try await store.saveRemoteNodeSessionDTO(room)
    try await keychain.storePassword("saved-pwd", forNodeKey: room.publicKey)

    let session = MockMeshCoreSession()
    let prefix = Data(room.publicKey.prefix(6))
    let gate = ReconnectGate()
    await session.setStubbedLoginResults([
      .success(LoginExchangeResult(
        info: LoginInfo(permissions: 0, isAdmin: true, publicKeyPrefix: prefix),
        mayAnswerEarlierLogin: false
      ))
    ])
    await session.setSendLoginHold { await gate.wait() }
    let service = RemoteNodeService(session: session, dataStore: store, keychainService: keychain)

    let reconnectTask = Task {
      await service.handleLinkReconnection(radioID: radioID, sessionIDs: [room.id])
    }
    try await waitUntil("background reconnection login started") {
      await session.loginInvocations.count == 1
    }

    try await service.logout(sessionID: room.id)
    await gate.release()
    await reconnectTask.value

    let saved = try #require(try await store.fetchRemoteNodeSession(id: room.id))
    #expect(!saved.isConnected)
    #expect(saved.permissionLevel == .guest)
    try? await keychain.deletePassword(forNodeKey: room.publicKey)
    await service.retire()
  }

  @Test
  func `downgraded Keychain login preserves stored admin permission and stays disconnected`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let keychain = KeychainService()
    let room = Self.makeRoomSession(radioID: radioID, isConnected: false, permissionLevel: .admin)
    try await store.saveRemoteNodeSessionDTO(room)
    try await keychain.storePassword("guest-pwd", forNodeKey: room.publicKey)

    let session = MockMeshCoreSession()
    let prefix = Data(room.publicKey.prefix(6))
    await session.setStubbedLoginResults([
      .success(LoginExchangeResult(
        info: LoginInfo(permissions: 0, isAdmin: false, publicKeyPrefix: prefix),
        mayAnswerEarlierLogin: false
      ))
    ])
    let service = RemoteNodeService(session: session, dataStore: store, keychainService: keychain)
    let stream = service.events()
    let events = Task {
      var collected: [RemoteNodeEvent] = []
      for await event in stream {
        collected.append(event)
      }
      return collected
    }

    await service.handleLinkReconnection(radioID: radioID, sessionIDs: [room.id])

    let saved = try #require(try await store.fetchRemoteNodeSession(id: room.id))
    #expect(!saved.isConnected)
    #expect(saved.permissionLevel == .admin)

    try? await keychain.deletePassword(forNodeKey: room.publicKey)
    await service.retire()
    service.finishEvents()

    let emitted = await events.value
    #expect(emitted.isEmpty)
  }
}

private actor ReconnectGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false

  func wait() async {
    guard !released else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }
}
