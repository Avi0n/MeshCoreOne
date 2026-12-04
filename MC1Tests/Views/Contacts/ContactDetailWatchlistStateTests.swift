import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("Contact details Watchlist membership")
@MainActor
struct ContactDetailWatchlistStateTests {
  @Test(arguments: [
    DeviceConnectionState.disconnected, .connecting, .connected, .syncing,
  ])
  func `membership does not start before the connection is ready`(
    connectionState: DeviceConnectionState
  ) throws {
    let radioID = UUID()
    let appState = try makeAppState(radioID: radioID, connectionState: connectionState)
    defer { appState.shutdown() }
    let state = makeState(appState: appState, radioID: radioID, isMyNode: false)
    defer { state.end() }

    state.requestWatchlistMembership(true)

    #expect(state.commandTaskForTesting(.watchlistMembership(true)) == nil)
    #expect(!state.currentContact.isMyNode)
    #expect(state.errorMessage == nil)
  }

  @Test
  func `membership waits for confirmation and ignores a repeat tap`() async throws {
    let radioID = UUID()
    let appState = try makeAppState(radioID: radioID, connectionState: .ready)
    defer { appState.shutdown() }
    let state = makeState(appState: appState, radioID: radioID, isMyNode: false)
    var response: CheckedContinuation<Void, Error>?
    var calls = 0
    defer {
      response?.resume(throwing: CancellationError())
      state.end()
    }
    state.beforeCommandForTesting = { operation in
      #expect(operation == .watchlistMembership)
      calls += 1
      try await withCheckedThrowingContinuation { response = $0 }
    }

    state.requestWatchlistMembership(true)
    let task = try #require(state.commandTaskForTesting(.watchlistMembership(true)))
    #expect(state.isSettingWatchlistMembership)
    try await waitUntil { response != nil }
    state.requestWatchlistMembership(true)
    #expect(calls == 1)
    response?.resume()
    response = nil
    await task.value

    #expect(state.currentContact.isMyNode)
    #expect(state.currentContact.isFavorite)
    #expect(state.errorMessage == nil)
    #expect(!state.isSettingWatchlistMembership)
  }

  @Test
  func `a failed membership leaves the mark off`() async throws {
    let radioID = UUID()
    let appState = try makeAppState(radioID: radioID, connectionState: .ready)
    defer { appState.shutdown() }
    let state = makeState(appState: appState, radioID: radioID, isMyNode: false)
    defer { state.end() }
    state.beforeCommandForTesting = { _ in throw ContactServiceError.invalidResponse }

    state.requestWatchlistMembership(true)
    await state.commandTaskForTesting(.watchlistMembership(true))?.value

    #expect(!state.currentContact.isMyNode)
    #expect(state.errorMessage != nil)
  }

  @Test
  func `ending the detail does not apply a membership that has not finished`() async throws {
    let radioID = UUID()
    let appState = try makeAppState(radioID: radioID, connectionState: .ready)
    defer { appState.shutdown() }
    let state = makeState(appState: appState, radioID: radioID, isMyNode: false)
    var response: CheckedContinuation<Void, Error>?
    state.beforeCommandForTesting = { _ in
      try await withCheckedThrowingContinuation { response = $0 }
    }
    state.requestWatchlistMembership(true)
    let task = try #require(state.commandTaskForTesting(.watchlistMembership(true)))
    try await waitUntil { response != nil }
    state.end()
    response?.resume()
    await task.value
    #expect(!state.currentContact.isMyNode)
  }

  @Test
  func `eligible companions start membership while V-contacts, sensors, rooms, and other radios do not`() throws {
    let radioID = UUID()
    let appState = try makeAppState(radioID: radioID, connectionState: .ready)
    defer { appState.shutdown() }
    let chat = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .chat)
    chat.beforeCommandForTesting = { _ in }
    defer { chat.end() }
    chat.requestWatchlistMembership(true)
    #expect(chat.commandTaskForTesting(.watchlistMembership(true)) != nil)

    let selfKey = Data(repeating: 0x11, count: ProtocolLimits.publicKeySize)
    let vKey = try #require(VContactIdentity.publicKey(forSelfPublicKey: selfKey))
    let vContact = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .chat, publicKey: vKey)
    vContact.beforeCommandForTesting = { _ in }
    defer { vContact.end() }
    vContact.requestWatchlistMembership(true)
    #expect(vContact.commandTaskForTesting(.watchlistMembership(true)) == nil)

    let sensor = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .sensor)
    sensor.beforeCommandForTesting = { _ in }
    defer { sensor.end() }
    sensor.requestWatchlistMembership(true)
    #expect(sensor.commandTaskForTesting(.watchlistMembership(true)) == nil)

    let room = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .room)
    room.beforeCommandForTesting = { _ in }
    defer { room.end() }
    room.requestWatchlistMembership(true)
    #expect(room.commandTaskForTesting(.watchlistMembership(true)) == nil)

    let unknown = makeState(appState: appState, radioID: radioID, isMyNode: false, typeRawValue: 0x7F)
    unknown.beforeCommandForTesting = { _ in }
    defer { unknown.end() }
    unknown.requestWatchlistMembership(true)
    #expect(unknown.commandTaskForTesting(.watchlistMembership(true)) == nil)

    let other = makeState(appState: appState, radioID: UUID(), isMyNode: false)
    other.beforeCommandForTesting = { _ in }
    defer { other.end() }
    other.requestWatchlistMembership(true)
    #expect(other.commandTaskForTesting(.watchlistMembership(true)) == nil)
  }

  @Test
  func `offline and cross-radio detail resolves isVContact from offlineDataStore`() async throws {
    let suiteName = "test.detail-vcontact.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let container = try PersistenceStore.createContainer(inMemory: true)
    let appState = AppState(modelContainer: container, defaults: defaults)
    defer { appState.shutdown() }

    let radioID = UUID()
    let otherRadioID = UUID()
    appState.connectionManager.persistConnection(deviceID: UUID(), radioID: radioID, deviceName: "Radio")
    let selfKey = Data(repeating: 0x31, count: ProtocolLimits.publicKeySize)
    let otherKey = Data(repeating: 0x32, count: ProtocolLimits.publicKeySize)
    let vKey = try #require(VContactIdentity.publicKey(forSelfPublicKey: selfKey))

    let store = try #require(appState.offlineDataStore)
    try await store.saveDevice(DeviceDTO(from: Device(radioID: radioID, publicKey: selfKey, nodeName: "Radio")))
    let otherDevice = DeviceDTO(from: Device(radioID: otherRadioID, publicKey: otherKey, nodeName: "Other"))
    try await store.saveDevice(otherDevice)

    appState.connectionManager.setTestState(connectionState: .disconnected, connectedDevice: nil)
    let vOffline = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .chat, publicKey: vKey)
    defer { vOffline.end() }
    vOffline.setActive(true, appState: appState)
    try await waitUntil { vOffline.isVContact }

    appState.connectionManager.setTestState(connectionState: .ready, connectedDevice: otherDevice)
    let vCrossRadio = makeState(appState: appState, radioID: radioID, isMyNode: false, type: .chat, publicKey: vKey)
    defer { vCrossRadio.end() }
    vCrossRadio.setActive(true, appState: appState)
    try await waitUntil { vCrossRadio.isVContact }

    let companion = makeState(
      appState: appState,
      radioID: radioID,
      isMyNode: false,
      type: .chat,
      publicKey: Data(repeating: 0x55, count: ProtocolLimits.publicKeySize)
    )
    defer { companion.end() }
    companion.setActive(true, appState: appState)
    try await Task.sleep(for: .milliseconds(50))
    #expect(!companion.isVContact)
  }

  private func makeAppState(radioID: UUID, connectionState: DeviceConnectionState) throws -> AppState {
    let appState = try AppState(modelContainer: PersistenceStore.createContainer(inMemory: true), isPlaceholder: true)
    let device = DeviceDTO(from: Device(
      radioID: radioID, publicKey: Data(repeating: 0x11, count: ProtocolLimits.publicKeySize), nodeName: "Radio"
    ))
    appState.connectionManager.setTestState(connectionState: connectionState, connectedDevice: device)
    return appState
  }

  private func makeState(
    appState: AppState,
    radioID: UUID,
    isMyNode: Bool,
    type: ContactType = .repeater,
    typeRawValue: UInt8? = nil,
    publicKey: Data = Data(repeating: 0x44, count: ProtocolLimits.publicKeySize)
  ) -> ContactDetailState {
    let state = ContactDetailState(contact: ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: publicKey,
      name: "Ridge",
      typeRawValue: typeRawValue ?? type.rawValue,
      lastHeardTimestamp: 0,
      isMyNode: isMyNode
    )))
    state.configure(appState: appState) {}
    return state
  }
}
