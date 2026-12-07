import Foundation
@testable import MC1Services
import os
import Testing
import UserNotifications

@Suite("NotificationService delivered message matching")
@MainActor
struct NotificationServiceDeliveredTests {
  @Test
  func `deliveredNotificationIdentifiers matches DM, channel, room, and reaction notifications`() async {
    let prunedDMID = UUID()
    let prunedChannelID = UUID()
    let prunedRoomID = UUID()
    let prunedTargetID = UUID()
    let survivingID = UUID()

    let requests: [UNNotificationRequest] = [
      UNNotificationRequest(
        identifier: prunedDMID.uuidString,
        content: makeContent(userInfo: ["messageID": prunedDMID.uuidString, "type": "directMessage"]),
        trigger: nil
      ),
      UNNotificationRequest(
        identifier: prunedChannelID.uuidString,
        content: makeContent(userInfo: ["messageID": prunedChannelID.uuidString, "type": "channelMessage"]),
        trigger: nil
      ),
      UNNotificationRequest(
        identifier: prunedRoomID.uuidString,
        content: makeContent(userInfo: ["messageID": prunedRoomID.uuidString, "type": "roomMessage"]),
        trigger: nil
      ),
      UNNotificationRequest(
        identifier: "reaction-\(prunedTargetID.uuidString)-Alice-1750000000",
        content: makeContent(userInfo: ["type": "reaction"]),
        trigger: nil
      ),
      UNNotificationRequest(
        identifier: survivingID.uuidString,
        content: makeContent(userInfo: ["messageID": survivingID.uuidString]),
        trigger: nil
      ),
      UNNotificationRequest(
        identifier: "low-battery-Radio",
        content: makeContent(userInfo: ["type": "lowBattery"]),
        trigger: nil
      ),
    ]

    let systemOps = NotificationService.SystemOperations(
      setBadgeCount: { _ in },
      deliveredRequests: { requests },
      removeDeliveredNotifications: { _ in }
    )

    let matched = await NotificationService.deliveredNotificationIdentifiers(
      forMessageIDs: [prunedDMID, prunedChannelID, prunedRoomID, prunedTargetID],
      systemOperations: systemOps
    )

    #expect(Set(matched) == [
      prunedDMID.uuidString,
      prunedChannelID.uuidString,
      prunedRoomID.uuidString,
      "reaction-\(prunedTargetID.uuidString)-Alice-1750000000",
    ])
  }

  private func makeContent(userInfo: [AnyHashable: Any]) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.userInfo = userInfo
    return content
  }
}
