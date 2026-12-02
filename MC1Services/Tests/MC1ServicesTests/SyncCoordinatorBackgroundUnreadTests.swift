import Foundation
@testable import MC1Services
import MeshCoreTestSupport
import Testing

@Suite("SyncCoordinator background unread counts")
@MainActor
struct SyncCoordinatorBackgroundUnreadTests {
  @Test(arguments: [false, true], [false, true])
  func `open conversation suppresses unread only while in the foreground`(
    isChannel: Bool,
    isInForeground: Bool
  ) async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID,
      appStateProvider: MockAppStateProvider(isInForeground: isInForeground)
    )
    defer { Task { await services.tearDown() } }
    // Stored unread counts are the assertion. Skip system notification delivery.
    services.notificationService.isSuppressingNotifications = true

    let expectedUnread = isInForeground ? 0 : 1
    if isChannel {
      let channel = ChannelDTO.testChannel(radioID: radioID)
      try await store.saveChannel(channel)
      services.notificationService.setActiveConversation(
        channelIndex: channel.index,
        channelRadioID: radioID
      )
      let message = MessageDTO.testChannelMessage(radioID: radioID, channelIndex: channel.index)
      let scope = try #require(await store.captureReceiveScope(radioID: radioID, link: .init()))
      try await services.syncCoordinator.updateChannelUnreadsAndNotify(
        messageDTO: message,
        channel: channel,
        dependencies: services.syncDependencies,
        scope: scope
      )
      let saved = try #require(await store.fetchChannel(id: channel.id))
      #expect(saved.unreadCount == expectedUnread)
    } else {
      let contact = ContactDTO.testContact(radioID: radioID)
      try await store.saveContact(contact)
      services.notificationService.setActiveConversation(contactID: contact.id)
      let message = MessageDTO.testDirectMessage(radioID: radioID, contactID: contact.id)
      let scope = try #require(await store.captureReceiveScope(radioID: radioID, link: .init()))
      let persisted = try #require(await store.fetchContact(id: contact.id))
      try await services.syncCoordinator.updateDMUnreadsAndNotify(
        messageDTO: message,
        contact: persisted,
        dependencies: services.syncDependencies,
        scope: scope
      )
      let saved = try #require(await store.fetchContact(id: contact.id))
      #expect(saved.unreadCount == expectedUnread)
    }
  }

  @Test
  func `suppressed channel arrival skips badge refresh while live mention schedules one after yield`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let suite = "SyncBadge.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for key in [AppStorageKey.notificationBadgeEnabled, .notifyContactMessages, .notifyChannelMessages, .notifyRoomMessages] {
      defaults.set(true, forKey: key.rawValue)
    }

    var badgeWrites: [Int] = []
    let ops = NotificationService.SystemOperations(
      setBadgeCount: { badgeWrites.append($0) },
      deliveredRequests: { [] },
      removeDeliveredNotifications: { _ in }
    )
    let notificationService = NotificationService(notificationDefaults: defaults, systemOperations: ops)
    notificationService.getBadgeCount = {
      await (try? store.getTotalUnreadCounts(radioID: radioID)) ?? (0, 0, 0)
    }
    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID,
      appStateProvider: MockAppStateProvider(isInForeground: false),
      notificationService: notificationService
    )
    defer { Task { await services.tearDown() } }

    let channel = ChannelDTO.testChannel(radioID: radioID, index: 0, notificationLevel: .mentionsOnly)
    try await store.saveChannel(channel)
    let scope = try #require(await store.captureReceiveScope(radioID: radioID, link: .init()))

    notificationService.isSuppressingNotifications = true
    var suppressedMention = MessageDTO.testChannelMessage(radioID: radioID, channelIndex: 0)
    suppressedMention.containsSelfMention = true
    try await services.syncCoordinator.updateChannelUnreadsAndNotify(
      messageDTO: suppressedMention,
      channel: channel,
      dependencies: services.syncDependencies,
      scope: scope
    )
    try await Task.sleep(for: .milliseconds(150))
    #expect(badgeWrites.isEmpty)

    notificationService.isSuppressingNotifications = false
    let nonMention = MessageDTO.testChannelMessage(radioID: radioID, channelIndex: 0)
    try await services.syncCoordinator.updateChannelUnreadsAndNotify(
      messageDTO: nonMention,
      channel: channel,
      dependencies: services.syncDependencies,
      scope: scope
    )
    try await Task.sleep(for: .milliseconds(150))
    #expect(badgeWrites.isEmpty)

    var liveMention = MessageDTO.testChannelMessage(radioID: radioID, channelIndex: 0)
    liveMention.containsSelfMention = true
    try await services.syncCoordinator.updateChannelUnreadsAndNotify(
      messageDTO: liveMention,
      channel: channel,
      dependencies: services.syncDependencies,
      scope: scope
    )
    try await waitUntil("live self-mention schedules badge refresh") {
      badgeWrites == [2]
    }
  }
}
