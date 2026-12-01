import Foundation
@testable import MC1Services
@testable import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("AdvertisementService flash quiet window", .serialized, .timeLimit(.minutes(1)))
struct AdvertisementServiceFlashQuietWindowTests {
  private let radioID = UUID()

  private func makePublicKey(seed: UInt8) -> Data {
    Data((0..<ProtocolLimits.publicKeySize).map { UInt8(($0 &+ Int(seed)) & 0xFF) })
  }

  private func makeContactFrame(
    publicKey: Data,
    name: String,
    lastModified: UInt32 = 1_700_000_100
  ) -> ContactFrame {
    ContactFrame(
      publicKey: publicKey,
      type: .chat,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      name: name,
      lastAdvertTimestamp: 1_700_000_000,
      latitude: 0,
      longitude: 0,
      lastModified: lastModified
    )
  }

  private func makeStore() async throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let device = DeviceDTO.testDevice(id: radioID, radioID: radioID, nodeName: "QuietWindowRadio")
    try await store.saveDevice(device)
    return store
  }

  private func startSession(
    transport: ConnectionTestRadioTransport,
    clock: TestClock
  ) async throws -> MeshCoreSession {
    let session = MeshCoreSession(transport: transport, clock: clock)
    try await session.start()
    return session
  }

  @Test(arguments: [false, true])
  func `isolated 0x80 and 0x81 wait default 12s debounce and do not fire at 5s`(isPathUpdate: Bool) async throws {
    let store = try await makeStore()
    let clock = TestClock()
    let session = MockMeshCoreSession()
    let contacts = ContactService(session: session, dataStore: store, syncCoordinator: nil, cleanupCoordinator: nil)
    let service = AdvertisementService(
      session: session,
      dataStore: store,
      contactService: contacts,
      advertSyncMinInterval: .zero,
      appStateProvider: MockAppStateProvider(isInForeground: true),
      clock: clock
    )

    let key = makePublicKey(seed: isPathUpdate ? 0x22 : 0x21)
    let recorder = SyncCallRecorder()
    await service.setDeltaSyncHandler { _ in
      if isPathUpdate {
        _ = try? await store.saveContact(
          radioID: radioID,
          from: self.makeContactFrame(publicKey: key, name: "Peer", lastModified: 1_700_000_200)
        )
      }
      await recorder.record()
      return .synced
    }

    _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: key, name: "Peer"))

    await service.startEventMonitoring(radioID: radioID)
    try await waitUntil("advert subscription should register") {
      await session.eventSubscriptionCount >= 1
    }

    if isPathUpdate {
      await session.yieldEvent(.pathUpdate(publicKey: key))
    } else {
      await session.yieldEvent(.advertisement(publicKey: key))
    }

    try await waitUntil("delta sync should sleep for 12s quiet window") {
      clock.sleeperCount == 1
    }

    clock.advance(by: .seconds(5))
    await Task.yield()
    #expect(await recorder.count == 0)
    #expect(clock.sleeperCount == 1)

    clock.advance(by: .seconds(6) + .milliseconds(999))
    await Task.yield()
    #expect(await recorder.count == 0)
    #expect(clock.sleeperCount == 1)

    clock.advance(by: .milliseconds(1))
    try await waitUntil("delta sync should fire once 12s elapses") {
      await recorder.count == 1
    }
    #expect(clock.sleeperCount == 0)

    await service.stopEventMonitoring()
    service.finishEvents()
  }

  @Test
  func `trailing-edge burst resets window and fires once 12s after final advert`() async throws {
    let store = try await makeStore()
    let clock = TestClock()
    let session = MockMeshCoreSession()
    let contacts = ContactService(session: session, dataStore: store, syncCoordinator: nil, cleanupCoordinator: nil)
    let service = AdvertisementService(
      session: session,
      dataStore: store,
      contactService: contacts,
      advertSyncMinInterval: .zero,
      appStateProvider: MockAppStateProvider(isInForeground: true),
      clock: clock
    )

    let keys = (0..<3).map { makePublicKey(seed: UInt8(0x30 + $0)) }
    let recorder = SyncCallRecorder()
    await service.setDeltaSyncHandler { _ in
      _ = try? await store.saveContact(
        radioID: radioID,
        from: self.makeContactFrame(publicKey: keys[2], name: "Node", lastModified: 1_700_000_200)
      )
      await recorder.record()
      return .synced
    }

    for key in keys {
      _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: key, name: "Node"))
    }

    await service.startEventMonitoring(radioID: radioID)
    try await waitUntil("advert subscription should register") {
      await session.eventSubscriptionCount >= 1
    }

    await session.yieldEvent(.advertisement(publicKey: keys[0]))
    try await waitUntil("initial 12s sleep should park") { clock.sleeperCount == 1 }

    clock.advance(by: .seconds(4))
    await session.yieldEvent(.advertisement(publicKey: keys[1]))
    try await waitUntil("second key should record before 8s mark") {
      await service.pendingAdvertKeys.contains(keys[1])
    }

    clock.advance(by: .seconds(4))
    await session.yieldEvent(.pathUpdate(publicKey: keys[2]))
    try await waitUntil("path key should record before 12s mark") {
      await service.pendingPathKeys.contains(keys[2])
    }

    clock.advance(by: .seconds(4))
    try await waitUntil("wake at t=12s should re-arm for remaining 8s") {
      clock.sleeperCount == 1
    }
    #expect(await recorder.count == 0)

    clock.advance(by: .seconds(7) + .milliseconds(999))
    await Task.yield()
    #expect(await recorder.count == 0)
    #expect(clock.sleeperCount == 1)

    clock.advance(by: .milliseconds(1))
    try await waitUntil("coalesced burst should fire at t=20s") {
      await recorder.count == 1
    }

    await service.stopEventMonitoring()
    service.finishEvents()
  }

  @Test
  func `continuous advert storm caps at 30s maxDebounce without starving`() async throws {
    let store = try await makeStore()
    let clock = TestClock()
    let session = MockMeshCoreSession()
    let contacts = ContactService(session: session, dataStore: store, syncCoordinator: nil, cleanupCoordinator: nil)
    let service = AdvertisementService(
      session: session,
      dataStore: store,
      contactService: contacts,
      advertSyncMinInterval: .zero,
      appStateProvider: MockAppStateProvider(isInForeground: true),
      clock: clock
    )

    let recorder = SyncCallRecorder()
    await service.setDeltaSyncHandler { _ in
      await recorder.record()
      return .synced
    }

    let keys = (0..<4).map { makePublicKey(seed: UInt8(0x41 + $0)) }
    for key in keys {
      _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: key, name: "Storm"))
    }

    await service.startEventMonitoring(radioID: radioID)
    try await waitUntil("advert subscription should register") {
      await session.eventSubscriptionCount >= 1
    }

    await session.yieldEvent(.advertisement(publicKey: keys[0]))
    try await waitUntil("first sleeper should park") { clock.sleeperCount == 1 }

    for (idx, step) in [8, 8, 8].enumerated() {
      clock.advance(by: .seconds(step))
      try await waitUntil("sleeper should re-arm after intermediate wake") {
        clock.sleeperCount == 1
      }
      await session.yieldEvent(.advertisement(publicKey: keys[idx + 1]))
      try await waitUntil("storm advert should be recorded") {
        await service.pendingAdvertKeys.contains(keys[idx + 1])
      }
    }

    #expect(await recorder.count == 0)
    clock.advance(by: .seconds(5) + .milliseconds(999))
    try await waitUntil("final 1ms cap sleeper should park") {
      clock.sleeperCount == 1
    }
    #expect(await recorder.count == 0)

    clock.advance(by: .milliseconds(1))
    try await waitUntil("30s maxDebounce cap should fire despite ongoing adverts") {
      await recorder.count == 1
    }

    await service.stopEventMonitoring()
    service.finishEvents()
  }

  @Test(arguments: [false, true])
  func `foreground return honors age of background advert against 12s quiet window`(
    isOldBackgroundAdvert: Bool
  ) async throws {
    let store = try await makeStore()
    let clock = TestClock()
    let session = MockMeshCoreSession()
    let scene = MockAppStateProvider(isInForeground: false)
    let contacts = ContactService(session: session, dataStore: store, syncCoordinator: nil, cleanupCoordinator: nil)
    let service = AdvertisementService(
      session: session,
      dataStore: store,
      contactService: contacts,
      advertSyncMinInterval: .zero,
      appStateProvider: scene,
      clock: clock
    )

    let recorder = SyncCallRecorder()
    await service.setDeltaSyncHandler { _ in
      await recorder.record()
      return .synced
    }

    let key = makePublicKey(seed: 0x51)
    _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: key, name: "BG"))

    await service.startEventMonitoring(radioID: radioID)
    try await waitUntil("advert subscription should register") {
      await session.eventSubscriptionCount >= 1
    }

    await session.yieldEvent(.advertisement(publicKey: key))
    try await waitUntil("background key should queue") {
      await service.pendingAdvertKeys.contains(key)
    }

    let elapsedInBackground: Int = isOldBackgroundAdvert ? 15 : 3
    clock.advance(by: .seconds(elapsedInBackground))
    await scene.setIsInForeground(true)
    await service.handleReturnToForeground()

    if isOldBackgroundAdvert {
      try await waitUntil("old background advert should fire immediately on foreground return") {
        await recorder.count == 1
      }
    } else {
      try await waitUntil("recent background advert should wait remaining 9s") {
        clock.sleeperCount == 1
      }
      clock.advance(by: .seconds(8) + .milliseconds(999))
      await Task.yield()
      #expect(await recorder.count == 0)
      clock.advance(by: .milliseconds(1))
      try await waitUntil("recent background advert should fire once remaining quiet window elapses") {
        await recorder.count == 1
      }
    }

    await service.stopEventMonitoring()
    service.finishEvents()
  }

  @Test
  func `bulk mutation suppresses mid-batch delta sync and defers 12s past final mutation`() async throws {
    let store = try await makeStore()
    let clock = TestClock()
    let session = MockMeshCoreSession()
    let contacts = ContactService(session: session, dataStore: store, syncCoordinator: nil, cleanupCoordinator: nil)
    let service = AdvertisementService(
      session: session,
      dataStore: store,
      contactService: contacts,
      advertSyncMinInterval: .zero,
      appStateProvider: MockAppStateProvider(isInForeground: true),
      clock: clock
    )

    let recorder = SyncCallRecorder()
    await service.setDeltaSyncHandler { _ in
      await recorder.record()
      return .synced
    }

    let key = makePublicKey(seed: 0x61)
    _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: key, name: "Bulk"))

    await service.startEventMonitoring(radioID: radioID)
    try await waitUntil("advert subscription should register") {
      await session.eventSubscriptionCount >= 1
    }

    await service.beginBulkContactMutation()
    await session.yieldEvent(.advertisement(publicKey: key))
    try await waitUntil("advert key should be recorded while bulk mutation is active") {
      await service.pendingAdvertKeys.contains(key)
    }
    #expect(clock.sleeperCount == 0)
    #expect(await recorder.count == 0)

    clock.advance(by: .seconds(25))
    await service.endBulkContactMutation(didMutateRadio: true)

    try await waitUntil("ending bulk mutation should arm 12s quiet window") {
      clock.sleeperCount == 1
    }
    clock.advance(by: .seconds(11) + .milliseconds(999))
    await Task.yield()
    #expect(await recorder.count == 0)

    clock.advance(by: .milliseconds(1))
    try await waitUntil("delta sync should fire 12s after bulk mutation ends") {
      await recorder.count == 1
    }

    await service.stopEventMonitoring()
    service.finishEvents()
  }

  @MainActor
  @Test
  func `ContactService removal defers sleeping delta sync via ServiceContainer wiring`() async throws {
    let radio = ConnectionTestRadioTransport()
    let clock = TestClock()
    let session = try await startSession(transport: radio, clock: clock)
    let store = try await makeStore()
    let defaults = try #require(UserDefaults(suiteName: "flash-quiet-window.\(UUID())"))
    let notifications = NotificationService(
      notificationDefaults: defaults,
      systemOperations: .init(
        setBadgeCount: { _ in },
        deliveredRequests: { [] },
        removeDeliveredNotifications: { _ in }
      )
    )
    let services = ServiceContainer(
      session: session,
      dataStore: store,
      radioID: radioID,
      notificationService: notifications
    )

    let recorder = SyncCallRecorder()
    await services.advertisementService.setDeltaSyncHandler { _ in
      await recorder.record()
      return .synced
    }
    await services.startEventMonitoring(radioID: radioID, enableAutoFetch: false)

    let keyA = makePublicKey(seed: 0x71)
    let keyB = makePublicKey(seed: 0x72)
    _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: keyA, name: "Advertised"))
    _ = try await store.saveContact(radioID: radioID, from: makeContactFrame(publicKey: keyB, name: "Removed"))

    await radio.inject(Data([ResponseCode.advertisement.rawValue]) + keyA)
    try await waitUntil("advert sleeper should park for 12s") {
      clock.sleeperCount == 1
    }

    clock.advance(by: .seconds(8))
    try await services.contactService.removeContact(radioID: radioID, publicKey: keyB)

    clock.advance(by: .seconds(4))
    try await waitUntil("t=12s wake should re-arm for remaining 8s past removeContact") {
      clock.sleeperCount == 1
    }
    #expect(await recorder.count == 0)

    clock.advance(by: .seconds(7) + .milliseconds(999))
    await Task.yield()
    #expect(await recorder.count == 0)

    clock.advance(by: .milliseconds(1))
    try await waitUntil("delta sync should run once removeContact quiet window finishes") {
      await recorder.count == 1
    }

    await services.tearDown()
    await session.stop()
  }
}

private actor SyncCallRecorder {
  private(set) var count = 0

  func record() {
    count += 1
  }
}
