// NotificationServiceTests.swift
import Foundation
@testable import MC1Services
import Testing
import UserNotifications

@Suite("NotificationService Tests")
struct NotificationServiceTests {
  @Test
  @MainActor
  func `Suppression flag defaults to false`() {
    let service = NotificationService()
    #expect(service.isSuppressingNotifications == false)
  }

  @Test
  @MainActor
  func `Suppression flag can be set and cleared`() {
    let service = NotificationService()

    service.isSuppressingNotifications = true
    #expect(service.isSuppressingNotifications == true)

    service.isSuppressingNotifications = false
    #expect(service.isSuppressingNotifications == false)
  }

  @Test
  @MainActor
  func `Suppression flag can be toggled multiple times`() {
    let service = NotificationService()

    // Toggle several times
    service.isSuppressingNotifications = true
    service.isSuppressingNotifications = false
    service.isSuppressingNotifications = true
    service.isSuppressingNotifications = true // Setting same value
    service.isSuppressingNotifications = false

    #expect(service.isSuppressingNotifications == false)
  }

  // MARK: - Routing Parsing Tests

  @Test
  func `parseResponse maps quick reply, mark read, and default taps`() {
    let contactID = UUID()
    let messageID = UUID()
    let radioID = UUID()
    let sessionID = UUID()

    #expect(
      NotificationService.parseResponse(
        actionIdentifier: NotificationAction.reply.rawValue,
        userInfo: ["contactID": contactID.uuidString],
        userText: "hi"
      ) == .directMessageReply(contactID: contactID, text: "hi")
    )
    #expect(
      NotificationService.parseResponse(
        actionIdentifier: NotificationAction.reply.rawValue,
        userInfo: ["channelIndex": 2, "radioID": radioID.uuidString],
        userText: "ch"
      ) == .channelReply(radioID: radioID, channelIndex: 2, text: "ch")
    )
    #expect(
      NotificationService.parseResponse(
        actionIdentifier: NotificationAction.markRead.rawValue,
        userInfo: ["sessionID": sessionID.uuidString, "messageID": messageID.uuidString],
        userText: nil
      ) == .roomMarkAsRead(sessionID: sessionID, messageID: messageID)
    )
    #expect(
      NotificationService.parseResponse(
        actionIdentifier: UNNotificationDefaultActionIdentifier,
        userInfo: ["type": "reaction", "messageID": messageID.uuidString, "contactID": contactID.uuidString],
        userText: nil
      ) == .reactionTap(contactID: contactID, channelIndex: nil, radioID: nil, messageID: messageID)
    )
    #expect(
      NotificationService.parseResponse(
        actionIdentifier: UNNotificationDefaultActionIdentifier,
        userInfo: ["type": "newContact", "contactID": contactID.uuidString],
        userText: nil
      ) == .newContactTap(contactID: contactID)
    )
  }

  @Test
  @MainActor
  func `shouldPresent suppresses notifications matching the active conversation`() {
    let service = NotificationService()
    let contactID = UUID()
    let radioID = UUID()
    let sessionID = UUID()

    service.setActiveConversation(contactID: contactID)
    #expect(service.shouldPresent(userInfo: ["contactID": contactID.uuidString]) == [])
    #expect(service.shouldPresent(userInfo: ["contactID": UUID().uuidString]) == [.banner, .sound, .badge])

    service.setActiveConversation(channelIndex: 3, channelRadioID: radioID)
    #expect(service.shouldPresent(userInfo: ["channelIndex": 3, "radioID": radioID.uuidString]) == [])
    #expect(service.shouldPresent(userInfo: ["channelIndex": 3, "radioID": UUID().uuidString]) == [.banner, .sound, .badge])

    service.setActiveConversation(roomSessionID: sessionID)
    #expect(service.shouldPresent(userInfo: ["sessionID": sessionID.uuidString]) == [])
  }

  @Test
  @MainActor
  func `Room message notification is suppressed when isSuppressingNotifications is true`() async {
    let service = NotificationService()
    service.isSuppressingNotifications = true

    // Should return without posting (no crash, no notification)
    await service.postRoomMessageNotification(
      roomName: "TestRoom",
      sessionID: UUID(),
      senderName: "Alice",
      messageText: "Hello",
      messageID: UUID(),
      notificationLevel: .all
    )

    // Badge count should not increment when suppressed
    #expect(service.badgeCount == 0)
  }

  @Test
  func `Notification category includes reaction`() {
    // Verify reaction category exists in the enum
    let category = NotificationCategory.reaction
    #expect(category.rawValue == "REACTION")
  }

  // MARK: - Room Notification Tests

  @Test
  @MainActor
  func `Active room session tracking can be set and cleared`() {
    let service = NotificationService()
    let sessionID = UUID()

    #expect(service.activeRoomSessionID == nil)

    service.activeRoomSessionID = sessionID
    #expect(service.activeRoomSessionID == sessionID)

    service.activeRoomSessionID = nil
    #expect(service.activeRoomSessionID == nil)
  }

  @Test
  @MainActor
  func `setActiveConversation populates only the passed slot and clears the rest`() {
    let service = NotificationService()
    let contactID = UUID()
    let channelRadioID = UUID()
    let roomSessionID = UUID()

    // Pre-populate every slot so the setter must clear the unpassed ones.
    service.activeContactID = contactID
    service.activeChannelIndex = 3
    service.activeChannelRadioID = channelRadioID
    service.activeRoomSessionID = roomSessionID

    // Opening a DM clears channel and room slots.
    service.setActiveConversation(contactID: contactID)
    #expect(service.activeContactID == contactID)
    #expect(service.activeChannelIndex == nil)
    #expect(service.activeChannelRadioID == nil)
    #expect(service.activeRoomSessionID == nil)

    // Opening a channel clears the contact slot.
    service.setActiveConversation(channelIndex: 5, channelRadioID: channelRadioID)
    #expect(service.activeContactID == nil)
    #expect(service.activeChannelIndex == 5)
    #expect(service.activeChannelRadioID == channelRadioID)
    #expect(service.activeRoomSessionID == nil)

    // Opening a room clears the channel slots.
    service.setActiveConversation(roomSessionID: roomSessionID)
    #expect(service.activeContactID == nil)
    #expect(service.activeChannelIndex == nil)
    #expect(service.activeChannelRadioID == nil)
    #expect(service.activeRoomSessionID == roomSessionID)
  }

  @Test
  @MainActor
  func `low battery notification is keyed by radio and uses the current message`() async throws {
    let fixture = try LowBatteryNotificationFixture()
    defer { fixture.cleanup() }
    let radioID = UUID()
    let posted = await fixture.service.postLowBatteryNotification(
      radioID: radioID,
      deviceName: "Field Radio",
      batteryPercentage: 15
    )
    #expect(posted)
    let request = try #require(fixture.recorder.requests.first)
    #expect(request.identifier == "low-battery-\(radioID.uuidString)")
    #expect(request.content.title == "Low Battery")
    #expect(request.content.body == "Field Radio battery is at 15%")
    #expect(request.content.userInfo["radioID"] as? String == radioID.uuidString)
    #expect(request.content.userInfo["batteryPercentage"] as? Int == 15)
    #expect(fixture.service.canPostLowBatteryNotification)
  }

  @Test
  @MainActor
  func `low battery notification follows a fresh enabled flag`() async throws {
    let fixture = try LowBatteryNotificationFixture()
    defer { fixture.cleanup() }
    // Contact messages off returns after the preference cache fills, before UserNotifications.
    fixture.defaults.set(false, forKey: AppStorageKey.notifyContactMessages.rawValue)
    await fixture.service.postDirectMessageNotification(
      from: "Ada",
      contactID: UUID(),
      messageText: "hello",
      messageID: UUID()
    )
    fixture.defaults.set(false, forKey: AppStorageKey.notifyLowBattery.rawValue)
    let posted = await fixture.service.postLowBatteryNotification(
      radioID: UUID(),
      deviceName: "Field Radio",
      batteryPercentage: 15
    )
    #expect(!posted)
    #expect(!fixture.service.canPostLowBatteryNotification)
    #expect(fixture.recorder.requests.isEmpty)
  }

  @Test
  @MainActor
  func `low battery notification is skipped when unauthorized or the system rejects it`() async throws {
    let fixture = try LowBatteryNotificationFixture()
    defer { fixture.cleanup() }
    fixture.service.setAuthorizedForTesting(false)
    let unauthorized = await fixture.service.postLowBatteryNotification(
      radioID: UUID(),
      deviceName: "Field Radio",
      batteryPercentage: 15
    )
    #expect(!unauthorized)
    #expect(fixture.recorder.requests.isEmpty)

    fixture.service.setAuthorizedForTesting(true)
    fixture.recorder.shouldFail = true
    let rejected = await fixture.service.postLowBatteryNotification(
      radioID: UUID(),
      deviceName: "Field Radio",
      batteryPercentage: 15
    )
    #expect(!rejected)
    #expect(fixture.recorder.requests.isEmpty)
  }
}

@MainActor
private final class LowBatteryNotificationRecorder {
  var requests: [UNNotificationRequest] = []
  var shouldFail = false
  private(set) var operations: NotificationService.SystemOperations!

  init() {
    operations = NotificationService.SystemOperations(
      setBadgeCount: { _ in },
      deliveredRequests: { [] },
      removeDeliveredNotifications: { _ in },
      addNotificationRequest: { [weak self] request in
        guard let self else { return }
        if self.shouldFail {
          throw LowBatteryNotificationPostError()
        }
        self.requests.append(request)
      }
    )
  }
}

private struct LowBatteryNotificationPostError: Error {}

@MainActor
private struct LowBatteryNotificationFixture {
  let defaults: UserDefaults
  let suiteName: String
  let recorder: LowBatteryNotificationRecorder
  let service: NotificationService

  init() throws {
    let suiteName = "test.low-battery-notification.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    let recorder = LowBatteryNotificationRecorder()
    let service = NotificationService(notificationDefaults: defaults, systemOperations: recorder.operations)
    service.setAuthorizedForTesting(true)
    self.defaults = defaults
    self.suiteName = suiteName
    self.recorder = recorder
    self.service = service
  }

  func cleanup() {
    defaults.removePersistentDomain(forName: suiteName)
  }
}
