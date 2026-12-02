import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import Testing
import UserNotifications

@Suite("NotificationCenterRouter Tests")
@MainActor
struct NotificationCenterRouterTests {
  @Test
  func `willPresent suppresses active DM while connected and shows banners offline`() throws {
    let contactID = UUID()
    let radioID = UUID()
    let router = NotificationCenterRouter()
    let appState = try AppState(
      modelContainer: PersistenceStore.createContainer(inMemory: true),
      isPlaceholder: true
    )
    defer { appState.shutdown() }
    router.adopt(appState)

    let session = MeshCoreSession(transport: MockTransport())
    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    defer {
      Task {
        await services.tearDown()
        await session.stop()
      }
    }
    services.notificationService.setActiveConversation(contactID: contactID)
    appState.connectionManager.setTestState(services: services)

    let dmUserInfo: [AnyHashable: Any] = ["contactID": contactID.uuidString]
    #expect(router.handleWillPresent(userInfo: dmUserInfo) == [])
    #expect(router.handleWillPresent(userInfo: ["contactID": UUID().uuidString]) == [.banner, .sound, .badge])

    appState.connectionManager.setTestState(services: .some(nil))
    #expect(router.handleWillPresent(userInfo: dmUserInfo) == [.banner, .sound, .badge])
  }

  @Test
  func `actions received before adopt replay in FIFO order on adopt`() async throws {
    let suite = "NotificationRouterBFU.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let router = NotificationCenterRouter()
    let radioID = UUID()
    let firstContact = makeContact(radioID: radioID)
    let secondContact = makeContact(radioID: radioID)

    await router.handleAction(.directMessageReply(contactID: firstContact.id, text: "buffered reply"))
    await router.handleAction(.directMessageTap(contactID: firstContact.id))
    await router.handleAction(.directMessageTap(contactID: secondContact.id))

    let container = try PersistenceStore.createContainer(inMemory: true)
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedDeviceID)
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)
    let appState = AppState(modelContainer: container, isPlaceholder: true, defaults: defaults)
    defer { appState.shutdown() }
    let store = appState.connectionManager.persistenceStore
    try await store.saveContact(firstContact)
    try await store.saveContact(secondContact)

    router.adopt(appState)
    await router.waitForPendingActions()

    #expect(appState.consumePendingDirectReply(forContactID: firstContact.id) == "buffered reply")
    #expect(appState.navigation.chatsSelectedRoute == .direct(secondContact))
  }

  @Test
  func `offline failed reconnect loss preserves notification navigation while live disconnect clears it`() async throws {
    let suite = "NotificationRouterLoss.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let radioID = UUID()
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedDeviceID)
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)
    let appState = try AppState(
      modelContainer: PersistenceStore.createContainer(inMemory: true),
      isPlaceholder: true,
      defaults: defaults
    )
    defer { appState.shutdown() }
    let router = NotificationCenterRouter()
    router.adopt(appState)

    let contact = makeContact(radioID: radioID)
    try await appState.connectionManager.persistenceStore.saveContact(contact)

    await router.handleAction(.directMessageTap(contactID: contact.id))
    #expect(appState.navigation.chatsSelectedRoute == .direct(contact))

    appState.connectionManager.setTestState(connectingDeviceID: contact.id)
    let offlineRetirement = appState.connectionManager.beginOwnedRetirement(
      previousRequest: nil,
      phase: .disconnected,
      closePhysical: false,
      retainMembership: false
    )
    #expect(offlineRetirement.receipt.retiredGeneration == nil)
    await appState.handleConnectionLoss(offlineRetirement.receipt)
    await offlineRetirement.worker.value

    #expect(appState.navigation.chatsSelectedRoute == .direct(contact))

    let liveReceipt = ConnectionLossReceipt(
      requestID: offlineRetirement.receipt.requestID,
      retiredGeneration: UUID()
    )
    appState.connectionManager.currentLossReceipt = liveReceipt
    await appState.handleConnectionLoss(liveReceipt)

    #expect(appState.navigation.chatsSelectedRoute == nil)
  }

  @Test
  func `offline tap navigates only for active radio partition`() async throws {
    let suite = "NotificationRouterTap.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let container = try PersistenceStore.createContainer(inMemory: true)
    let activeRadioID = UUID()
    let otherRadioID = UUID()
    defaults.set(activeRadioID.uuidString, forKey: PersistenceKeys.lastConnectedDeviceID)
    defaults.set(activeRadioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)
    let appState = AppState(modelContainer: container, isPlaceholder: true, defaults: defaults)
    defer { appState.shutdown() }
    let router = NotificationCenterRouter()
    router.adopt(appState)

    let store = appState.connectionManager.persistenceStore
    try await store.saveDevice(makeDevice(id: activeRadioID, radioID: activeRadioID))

    let activeContact = makeContact(radioID: activeRadioID)
    let otherContact = makeContact(radioID: otherRadioID)
    try await store.saveContact(activeContact)
    try await store.saveContact(otherContact)

    await router.handleAction(.directMessageTap(contactID: otherContact.id))
    #expect(appState.navigation.chatsSelectedRoute == nil)

    await router.handleAction(.directMessageTap(contactID: activeContact.id))
    #expect(appState.navigation.chatsSelectedRoute == .direct(activeContact))
  }

  @Test
  func `offline DM mark-as-read clears unreads, mentions, delivered notifications, and updates badge`() async throws {
    let suite = "NotificationRouterMarkRead.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let radioID = UUID()
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedDeviceID)
    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)
    for key in [AppStorageKey.notificationBadgeEnabled, .notifyContactMessages, .notifyChannelMessages, .notifyRoomMessages] {
      defaults.set(true, forKey: key.rawValue)
    }

    let container = try PersistenceStore.createContainer(inMemory: true)
    let appState = AppState(modelContainer: container, isPlaceholder: true, defaults: defaults)
    defer { appState.shutdown() }

    let store = appState.connectionManager.persistenceStore
    let contact = makeContact(radioID: radioID, unreadCount: 3, unreadMentionCount: 2)
    try await store.saveContact(contact)
    let channel = makeChannel(radioID: radioID, index: 1, unreadCount: 4, unreadMentionCount: 1)
    try await store.saveChannel(channel)

    let msgContent = UNMutableNotificationContent()
    msgContent.userInfo = ["contactID": contact.id.uuidString]
    let otherContent = UNMutableNotificationContent()
    otherContent.userInfo = ["contactID": UUID().uuidString]
    let recorder = RouterSystemRecorder(requests: [
      UNNotificationRequest(identifier: "dm-1", content: msgContent, trigger: nil),
      UNNotificationRequest(identifier: "dm-2", content: msgContent, trigger: nil),
      UNNotificationRequest(identifier: "other", content: otherContent, trigger: nil)
    ])

    await appState.handleNotificationAction(
      .directMessageMarkAsRead(contactID: contact.id, messageID: UUID()),
      systemOperations: recorder.operations
    )

    let updated = try #require(try await store.fetchContact(id: contact.id))
    #expect(updated.unreadCount == 0)
    #expect(updated.unreadMentionCount == 0)
    #expect(recorder.removed == ["dm-1", "dm-2"])
    #expect(recorder.badges == [4])
  }

  @Test
  func `offline DM quick reply stages draft onto AppState`() async throws {
    let appState = try AppState(
      modelContainer: PersistenceStore.createContainer(inMemory: true),
      isPlaceholder: true
    )
    defer { appState.shutdown() }
    let router = NotificationCenterRouter()
    router.adopt(appState)

    let contactID = UUID()
    await router.handleAction(.directMessageReply(contactID: contactID, text: "offline draft"))

    #expect(appState.consumePendingDirectReply(forContactID: contactID) == "offline draft")
  }

  private func makeDevice(id: UUID, radioID: UUID) -> DeviceDTO {
    DeviceDTO(
      id: id, radioID: radioID, publicKey: Data(repeating: 0x01, count: 32),
      nodeName: "TestNode", firmwareVersion: 14, firmwareVersionString: "1.18.0",
      manufacturerName: "Test", buildDate: "", maxContacts: 100, maxChannels: 16,
      frequency: 915_000, bandwidth: 250_000, spreadingFactor: 10, codingRate: 5,
      txPower: 20, maxTxPower: 20, latitude: 0, longitude: 0, blePin: 0,
      clientRepeat: false, pathHashMode: 0, manualAddContacts: false, autoAddConfig: 0,
      autoAddMaxHops: 0, multiAcks: 0, telemetryModeBase: 0, telemetryModeLoc: 0,
      telemetryModeEnv: 0, advertLocationPolicy: 0, lastConnected: Date(),
      lastContactSync: 0, isActive: true, ocvPreset: nil,
      customOCVArrayString: nil, connectionMethods: []
    )
  }

  private func makeContact(
    radioID: UUID,
    unreadCount: Int = 0,
    unreadMentionCount: Int = 0
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(), radioID: radioID, publicKey: Data(repeating: 0xAA, count: 32),
      name: "Contact", typeRawValue: 0x01, flags: 0, outPathLength: 0, outPath: Data(),
      lastAdvertTimestamp: 0, latitude: 0, longitude: 0, lastModified: 0,
      lastHeardTimestamp: nil, nickname: nil, isBlocked: false, isMuted: false,
      isFavorite: false, lastMessageDate: nil, unreadCount: unreadCount,
      unreadMentionCount: unreadMentionCount, ocvPreset: nil, customOCVArrayString: nil
    )
  }

  private func makeChannel(
    radioID: UUID,
    index: UInt8,
    unreadCount: Int,
    unreadMentionCount: Int
  ) -> ChannelDTO {
    ChannelDTO(
      id: UUID(), radioID: radioID, index: index, name: "Ops",
      secret: Data(repeating: 0x5A, count: 16), isEnabled: true,
      lastMessageDate: nil, unreadCount: unreadCount,
      unreadMentionCount: unreadMentionCount, notificationLevel: .all, isPinned: false
    )
  }
}

@MainActor
private final class RouterSystemRecorder {
  var requests: [UNNotificationRequest]
  var removed: [String] = []
  var badges: [Int] = []

  init(requests: [UNNotificationRequest]) {
    self.requests = requests
  }

  var operations: NotificationService.SystemOperations {
    .init(
      setBadgeCount: { self.badges.append($0) },
      deliveredRequests: { self.requests },
      removeDeliveredNotifications: { self.removed.append(contentsOf: $0) }
    )
  }
}
