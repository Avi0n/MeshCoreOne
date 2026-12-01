import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

extension ContactCleanupTests {
  @Test(arguments: [
    (platform: DevicePlatform.nrf52, totalStale: 55, expectedRemoved: 50, expectedDeferred: 5),
    (platform: DevicePlatform.esp32, totalStale: 25, expectedRemoved: 20, expectedDeferred: 5),
    (platform: DevicePlatform.unknown, totalStale: 23, expectedRemoved: 20, expectedDeferred: 3)
  ])
  func `removeStaleNodes removes oldest first, respects platform cap, and excludes V-contact`(
    scenario: (platform: DevicePlatform, totalStale: Int, expectedRemoved: Int, expectedDeferred: Int)
  ) async throws {
    let env = try await makeHardeningEnvironment(
      staleCount: scenario.totalStale,
      includeVContact: true,
      platform: scenario.platform
    )
    defer { env.stop() }

    let responder = Task {
      for count in 1...scenario.expectedRemoved {
        try await waitForCommands(count, transport: env.transport)
        await env.transport.simulateOK()
      }
    }

    let result = try await env.manager.removeStaleNodes(olderThanDays: 7)
    try await responder.value

    #expect(result.removed == scenario.expectedRemoved)
    #expect(result.total == scenario.expectedRemoved)
    #expect(result.deferredCount == scenario.expectedDeferred)

    let remaining = try await env.services.dataStore.fetchContacts(radioID: env.radioID)
    let remainingKeys = Set(remaining.map(\.publicKey))
    #expect(remainingKeys.contains(env.vContactKey))

    let nonVRemaining = remaining.filter { $0.publicKey != env.vContactKey }
    let remainingTimestamps = nonVRemaining.map(\.recencyTimestamp).sorted()
    let expectedNewestTimestamps = Array(env.staleTimestamps.sorted().suffix(scenario.expectedDeferred))
    #expect(remainingTimestamps == expectedNewestTimestamps)
  }

  @Test
  func `automatic cleanup skips in background and runs on foreground return preserving shortcut publish`() async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 2, platform: .nrf52)
    defer { env.stop() }
    try await env.services.dataStore.batchSaveChannels(
      radioID: env.radioID,
      configured: [ChannelInfo(index: 0, name: "Ops", secret: Data(repeating: 0x5A, count: 16))],
      unconfiguredIndices: [],
      pruneBeyond: 1
    )

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.setBLELifecycleOverridesForTesting(enterBackground: {}, becomeActive: {})
    var publishedCount = 0
    appState.updateShortcutParametersForTesting = { publishedCount += 1 }

    appState.scenePhaseOverride = .background
    await appState.handleDeviceSynced(hasCleanRecipientData: true)
    #expect(appState.staleNodeCleanupTask == nil)
    #expect(await env.transport.sentData.isEmpty)
    #expect(publishedCount == 1)

    appState.scenePhaseOverride = .active
    let responder = Task {
      try await waitForCommands(1, transport: env.transport)
      await env.transport.simulateReceive(Data([ResponseCode.battery.rawValue, 0xA0, 0x0F]))
      for count in 2...3 {
        try await waitForCommands(count, transport: env.transport)
        await env.transport.simulateOK()
      }
    }
    await appState.handleReturnToForeground()
    let running = try #require(appState.staleNodeCleanupTask)
    try await responder.value
    await running.value

    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).isEmpty)
    #expect(publishedCount == 2)
    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) > 0)
  }

  @Test
  func `backgrounding mid-cleanup pauses cooperatively after in-flight contact without stamping cooldown`() async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 3, platform: .nrf52)
    defer { env.stop() }

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.setBLELifecycleOverridesForTesting(enterBackground: {}, becomeActive: {})
    appState.scenePhaseOverride = .active

    #expect(appState.performStaleNodeCleanup())
    let running = try #require(appState.staleNodeCleanupTask)
    try await waitForCommands(1, transport: env.transport)

    appState.scenePhaseOverride = .background
    await env.transport.simulateOK()
    await running.value

    #expect(await env.transport.sentData.count == 1)
    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).count == 2)
    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) == 0)
    #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] == nil)

    appState.scenePhaseOverride = .active
    let responder = Task {
      try await waitForCommands(2, transport: env.transport)
      await env.transport.simulateReceive(Data([ResponseCode.battery.rawValue, 0xA0, 0x0F]))
      for count in 3...4 {
        try await waitForCommands(count, transport: env.transport)
        await env.transport.simulateOK()
      }
    }
    await appState.handleReturnToForeground()
    let resumed = try #require(appState.staleNodeCleanupTask)
    try await responder.value
    await resumed.value

    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).isEmpty)
    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) > 0)
  }

  @Test
  func `partial error arms 15-minute backoff without stamping cooldown and force clears it`() async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 3, platform: .nrf52)
    defer { env.stop() }

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.scenePhaseOverride = .active

    #expect(appState.performStaleNodeCleanup())
    let firstRun = try #require(appState.staleNodeCleanupTask)
    try await waitForCommands(1, transport: env.transport)
    await env.transport.simulateOK()
    try await waitForCommands(2, transport: env.transport)
    await env.transport.simulateError(code: ProtocolError.illegalArgument.rawValue)
    await firstRun.value

    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) == 0)
    let backoffDeadline = try #require(appState.staleNodeCleanupBackoffUntil[env.radioID])
    #expect(backoffDeadline > Date())
    #expect(!appState.performStaleNodeCleanup())

    #expect(appState.performStaleNodeCleanup(force: true))
    let forcedRun = try #require(appState.staleNodeCleanupTask)
    for count in 3...4 {
      try await waitForCommands(count, transport: env.transport)
      await env.transport.simulateOK()
    }
    await forcedRun.value

    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).isEmpty)
    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) > 0)
    #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] == nil)
  }

  @Test(arguments: [false, true])
  func `retireLostBLE during cleanup arms backoff only for unintended disconnects`(
    userDisconnected: Bool
  ) async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 3, platform: .nrf52)
    defer { env.stop() }

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.scenePhaseOverride = .active

    let device = try #require(env.manager.connectedDevice)
    let request = try #require(env.manager.desiredRequest)

    #expect(appState.performStaleNodeCleanup())
    let running = try #require(appState.staleNodeCleanupTask)
    try await waitForCommands(1, transport: env.transport)

    if userDisconnected {
      let disconnectTask = Task {
        _ = await env.manager.disconnect(reason: .userInitiated)
      }
      try await waitUntil("disconnect should detach services") {
        env.manager.services == nil
      }
      await env.transport.simulateOK()
      await disconnectTask.value
    } else {
      let origin = BLELifecycleOrigin(deviceID: device.id, generation: 1, eventTime: request.admittedAt)
      let lossTask = Task {
        await env.manager.handleBLELifecycleEvent(.disconnected(origin, error: nil))
      }
      try await waitUntil("beginOwnedRetirement should detach services") {
        env.manager.services == nil
      }
      await env.transport.simulateOK()
      await lossTask.value
    }
    await running.value

    if userDisconnected {
      #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] == nil)
    } else {
      #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] != nil)
      #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) == 0)
    }
  }

  @Test
  func `onAutoReconnectStarted mid-cleanup cancels task and arms backoff`() async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 3, platform: .nrf52)
    defer { env.stop() }

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.scenePhaseOverride = .active

    #expect(appState.performStaleNodeCleanup())
    let running = try #require(appState.staleNodeCleanupTask)
    try await waitForCommands(1, transport: env.transport)

    let request = try #require(env.manager.desiredRequest)
    let receipt = ConnectionLossReceipt(requestID: request.id, retiredGeneration: env.manager.installedLink?.generation)
    env.manager.currentLossReceipt = receipt
    env.manager.setTestState(services: .some(nil), connectedDevice: .some(nil))
    await env.manager.onAutoReconnectStarted?(receipt)
    await running.value

    #expect(appState.staleNodeCleanupTask == nil)
    #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] != nil)
  }

  @Test
  func `capped backlog pass arms 15-minute backoff without stamping cooldown until final pass`() async throws {
    configureAutomaticCleanup()
    let env = try await makeHardeningEnvironment(staleCount: 22, platform: .esp32)
    defer { env.stop() }

    let appState = AppState(
      modelContainer: env.manager.modelContainer,
      isPlaceholder: true,
      defaults: defaults,
      injectedConnectionManager: env.manager
    )
    defer { appState.shutdown() }
    appState.scenePhaseOverride = .active

    let pass1Responder = Task {
      for count in 1...20 {
        try await waitForCommands(count, transport: env.transport)
        await env.transport.simulateOK()
      }
    }
    #expect(appState.performStaleNodeCleanup())
    let pass1 = try #require(appState.staleNodeCleanupTask)
    try await pass1Responder.value
    await pass1.value

    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) == 0)
    #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] != nil)
    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).count == 2)
    #expect(!appState.performStaleNodeCleanup())

    appState.staleNodeCleanupBackoffUntil[env.radioID] = .distantPast
    let pass2Responder = Task {
      for count in 21...22 {
        try await waitForCommands(count, transport: env.transport)
        await env.transport.simulateOK()
      }
    }
    #expect(appState.performStaleNodeCleanup())
    let pass2 = try #require(appState.staleNodeCleanupTask)
    try await pass2Responder.value
    await pass2.value

    #expect(try await env.services.dataStore.fetchContacts(radioID: env.radioID).isEmpty)
    #expect(defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue) > 0)
    #expect(appState.staleNodeCleanupBackoffUntil[env.radioID] == nil)
  }
}

private extension ContactCleanupTests {
  struct HardeningEnvironment {
    let manager: ConnectionManager
    let services: ServiceContainer
    let session: MeshCoreSession
    let transport: MockTransport
    let radioID: UUID
    let vContactKey: Data
    let staleTimestamps: [UInt32]

    @MainActor
    func stop() {
      manager.stopReconnectionWatchdog()
      Task {
        await services.tearDown()
        await session.stop()
      }
    }
  }

  func makeHardeningEnvironment(
    staleCount: Int,
    includeVContact: Bool = false,
    platform: DevicePlatform
  ) async throws -> HardeningEnvironment {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container, defaults: defaults)
    let radioID = UUID()
    let selfKey = Data(repeating: 1, count: ProtocolLimits.publicKeySize)
    let store = manager.persistenceStore
    try await store.saveDevice(DeviceDTO(from: Device(
      radioID: radioID, publicKey: selfKey, nodeName: "Test"
    )))
    let (session, transport) = try await makeSession()
    let services = ServiceContainer(session: session, dataStore: store, radioID: radioID)

    let baseTimestamp = UInt32(Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970)
    var frames: [ContactFrame] = []
    var timestamps: [UInt32] = []
    for index in 0..<staleCount {
      var key = Data(repeating: 0, count: ProtocolLimits.publicKeySize)
      key[0] = UInt8(index & 0xFF)
      key[1] = UInt8((index >> 8) & 0xFF)
      key[2] = 0xAA
      let ts = baseTimestamp + UInt32(index * 100)
      timestamps.append(ts)
      frames.append(ContactFrame(
        publicKey: key,
        type: .chat,
        flags: 0,
        outPathLength: 0,
        outPath: Data(),
        name: "Stale \(index)",
        lastAdvertTimestamp: ts,
        latitude: 0,
        longitude: 0,
        lastModified: ts
      ))
    }

    let vKey = VContactIdentity.publicKey(forSelfPublicKey: selfKey) ?? Data(repeating: 0xFE, count: 32)
    if includeVContact {
      frames.append(ContactFrame(
        publicKey: vKey,
        type: .chat,
        flags: 0,
        outPathLength: 0,
        outPath: Data(),
        name: "V-Contact",
        lastAdvertTimestamp: baseTimestamp,
        latitude: 0,
        longitude: 0,
        lastModified: baseTimestamp
      ))
    }

    _ = try await store.batchSaveContacts(radioID: radioID, from: frames)
    try await manager.setTestState(
      connectionState: .ready,
      services: services,
      session: session,
      connectedDevice: store.fetchDevice(radioID: radioID),
      connectionIntent: .wantsConnection(),
      detectedPlatform: platform
    )
    return HardeningEnvironment(
      manager: manager,
      services: services,
      session: session,
      transport: transport,
      radioID: radioID,
      vContactKey: vKey,
      staleTimestamps: timestamps
    )
  }
}
