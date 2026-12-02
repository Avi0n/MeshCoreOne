import Foundation
@testable import MC1Services
import MeshCore
import Testing
import UserNotifications

@Suite("NotificationActionHandler Tests")
struct NotificationActionHandlerTests {
  /// Minimal provider for channel-name fallback selection tests.
  private struct MockStringProvider: NotificationStringProvider {
    func discoveryNotificationTitle(for type: ContactType) -> String {
      "Mock Title"
    }

    var replyActionTitle: String {
      "Mock Reply"
    }

    var sendButtonTitle: String {
      "Mock Send"
    }

    var messagePlaceholder: String {
      "Mock Placeholder"
    }

    var markAsReadActionTitle: String {
      "Mock Mark as Read"
    }

    var lowBatteryTitle: String {
      "Mock Low Battery"
    }

    func lowBatteryBody(deviceName: String, percentage: Int) -> String {
      "Mock Battery"
    }

    var quickReplyFailedTitle: String {
      "Mock Not Sent"
    }

    func quickReplyFailedBody(conversationName: String) -> String {
      "Mock Failed"
    }

    var unknownContactName: String {
      "Mock Unknown"
    }

    func defaultChannelName(index: Int) -> String {
      "Localized Channel \(index)"
    }

    func reactionNotificationBody(emoji: String, messagePreview: String) -> String {
      "Mock reacted \(emoji) to \(messagePreview)"
    }
  }

  @MainActor
  private func makeHandler() async throws -> NotificationActionHandler {
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let services = try await ServiceContainer.forTesting(session: session)
    return services.notificationActionHandler
  }

  // MARK: - Reaction Configure Guard

  @Test
  @MainActor
  func `Handler is not configured before configure() is called`() async throws {
    let handler = try await makeHandler()
    #expect(handler.isConfigured == false)
  }

  @Test
  @MainActor
  func `Handler is configured after configure() is called`() async throws {
    let handler = try await makeHandler()
    handler.configure(isConnectionReady: { _ in true }, localNodeName: { nil })
    #expect(handler.isConfigured == true)
  }

  // MARK: - Reaction Preview Truncation

  @Test
  func `Text at 49 characters is returned unchanged`() {
    let text = String(repeating: "a", count: 49)
    #expect(NotificationActionHandler.reactionPreview(for: text) == text)
  }

  @Test
  func `Text at exactly 50 characters is returned unchanged`() {
    let text = String(repeating: "b", count: 50)
    #expect(NotificationActionHandler.reactionPreview(for: text) == text)
  }

  @Test
  func `Text at 51 characters is truncated to 47 plus ellipsis`() {
    let text = String(repeating: "c", count: 51)
    let expected = String(repeating: "c", count: 47) + "..."
    #expect(NotificationActionHandler.reactionPreview(for: text) == expected)
  }

  // MARK: - Channel Display Name Fallback

  @Test
  @MainActor
  func `Stored channel name wins over the localized fallback`() async throws {
    let handler = try await makeHandler()
    #expect(handler.channelDisplayName(name: "Rescue Net", index: 2) == "Rescue Net")
  }

  @Test
  @MainActor
  func `Missing name falls back to the string provider`() async throws {
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let services = try await ServiceContainer.forTesting(session: session)
    services.notificationService.setStringProvider(MockStringProvider())
    let handler = services.notificationActionHandler
    #expect(handler.channelDisplayName(name: nil, index: 3) == "Localized Channel 3")
  }

  @Test
  @MainActor
  func `Missing name and provider fall back to the English literal`() async throws {
    let handler = try await makeHandler()
    #expect(handler.channelDisplayName(name: nil, index: 7) == "Channel 7")
  }

  // MARK: - Mark as Read

  @Test
  @MainActor
  func `handleMarkAsRead clears DM unreads, mentions, and conversation notifications even without matching message`() async throws {
    let radioID = UUID()
    let recorder = ActionSystemRecorder()
    let notificationService = NotificationService(
      notificationDefaults: .standard,
      systemOperations: recorder.operations
    )
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let services = ServiceContainer(
      session: session,
      dataStore: store,
      radioID: radioID,
      notificationService: notificationService
    )
    let contact = ContactDTO.testContact(
      radioID: radioID,
      unreadCount: 3,
      unreadMentionCount: 2
    )
    try await store.saveContact(contact)

    let matchContent = UNMutableNotificationContent()
    matchContent.userInfo = ["contactID": contact.id.uuidString]
    let otherContent = UNMutableNotificationContent()
    otherContent.userInfo = ["contactID": UUID().uuidString]
    recorder.requests = [
      UNNotificationRequest(identifier: "c1", content: matchContent, trigger: nil),
      UNNotificationRequest(identifier: "c2", content: matchContent, trigger: nil),
      UNNotificationRequest(identifier: "other", content: otherContent, trigger: nil)
    ]

    await services.notificationActionHandler.handleMarkAsRead(
      contactID: contact.id,
      messageID: UUID()
    )

    let updated = try #require(try await store.fetchContact(id: contact.id))
    #expect(updated.unreadCount == 0)
    #expect(updated.unreadMentionCount == 0)
    #expect(recorder.removed == ["c1", "c2"])
  }

  @Test
  @MainActor
  func `handleChannelMarkAsRead clears channel unreads, mentions, and conversation notifications`() async throws {
    let radioID = UUID()
    let recorder = ActionSystemRecorder()
    let notificationService = NotificationService(
      notificationDefaults: .standard,
      systemOperations: recorder.operations
    )
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let services = ServiceContainer(
      session: session,
      dataStore: store,
      radioID: radioID,
      notificationService: notificationService
    )
    let channel = ChannelDTO.testChannel(
      radioID: radioID, index: 2, unreadCount: 4, unreadMentionCount: 2
    )
    try await store.saveChannel(channel)

    let matchContent = UNMutableNotificationContent()
    matchContent.userInfo = ["channelIndex": 2, "radioID": radioID.uuidString]
    recorder.requests = [
      UNNotificationRequest(identifier: "ch1", content: matchContent, trigger: nil),
      UNNotificationRequest(identifier: "ch2", content: matchContent, trigger: nil)
    ]

    await services.notificationActionHandler.handleChannelMarkAsRead(
      radioID: radioID,
      channelIndex: 2,
      messageID: UUID()
    )

    let updated = try #require(try await store.fetchChannel(radioID: radioID, index: 2))
    #expect(updated.unreadCount == 0)
    #expect(updated.unreadMentionCount == 0)
    #expect(recorder.removed == ["ch1", "ch2"])
  }

  @Test
  @MainActor
  func `handleRoomMarkAsRead resets room unread count directly and clears room notifications`() async throws {
    let radioID = UUID()
    let recorder = ActionSystemRecorder()
    let notificationService = NotificationService(
      notificationDefaults: .standard,
      systemOperations: recorder.operations
    )
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let services = ServiceContainer(
      session: session,
      dataStore: store,
      radioID: radioID,
      notificationService: notificationService
    )
    let room = RemoteNodeSessionDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0xAA, count: 32),
      name: "Room",
      role: .roomServer,
      latitude: 0,
      longitude: 0,
      isConnected: false,
      permissionLevel: .readWrite,
      lastConnectedDate: nil,
      lastBatteryMillivolts: nil,
      lastUptimeSeconds: nil,
      lastNoiseFloor: nil,
      unreadCount: 5,
      notificationLevel: .all,
      isPinned: false,
      lastRxAirtimeSeconds: nil,
      neighborCount: 0,
      lastSyncTimestamp: 0,
      lastMessageDate: nil
    )
    try await store.saveRemoteNodeSessionDTO(room)

    let roomContent = UNMutableNotificationContent()
    roomContent.userInfo = ["sessionID": room.id.uuidString]
    recorder.requests = [
      UNNotificationRequest(identifier: "r1", content: roomContent, trigger: nil),
      UNNotificationRequest(identifier: "r2", content: roomContent, trigger: nil)
    ]

    await services.notificationActionHandler.handleRoomMarkAsRead(
      sessionID: room.id,
      messageID: UUID()
    )

    let updated = try #require(try await store.fetchRemoteNodeSession(id: room.id))
    #expect(updated.unreadCount == 0)
    #expect(recorder.removed == ["r1", "r2"])
  }
}

@MainActor
private final class ActionSystemRecorder {
  var requests: [UNNotificationRequest] = []
  var removed: [String] = []

  var operations: NotificationService.SystemOperations {
    .init(
      setBadgeCount: { _ in },
      deliveredRequests: { self.requests },
      removeDeliveredNotifications: { self.removed.append(contentsOf: $0) }
    )
  }
}
