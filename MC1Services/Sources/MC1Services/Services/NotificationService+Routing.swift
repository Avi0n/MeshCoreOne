import Foundation
import os
import UserNotifications

public enum NotificationUserAction: Sendable, Equatable {
  case directMessageReply(contactID: UUID, text: String)
  case channelReply(radioID: UUID, channelIndex: UInt8, text: String)
  case directMessageMarkAsRead(contactID: UUID, messageID: UUID)
  case channelMarkAsRead(radioID: UUID, channelIndex: UInt8, messageID: UUID)
  case roomMarkAsRead(sessionID: UUID, messageID: UUID)
  case reactionTap(contactID: UUID?, channelIndex: UInt8?, radioID: UUID?, messageID: UUID)
  case newContactTap(contactID: UUID)
  case directMessageTap(contactID: UUID)
  case channelTap(radioID: UUID, channelIndex: UInt8)
  case roomTap(sessionID: UUID)
}

public extension NotificationService {
  private static let routingLogger = Logger(subsystem: "com.mc1", category: "Notifications")

  nonisolated static func parseResponse(
    actionIdentifier: String,
    userInfo: [AnyHashable: Any],
    userText: String?
  ) -> NotificationUserAction? {
    switch actionIdentifier {
    case NotificationAction.reply.rawValue:
      guard let replyText = userText else { return nil }
      if let contactID = uuidValue(forKey: "contactID", in: userInfo) {
        return .directMessageReply(contactID: contactID, text: replyText)
      }
      if let channelIndex = channelIndexValue(in: userInfo),
         let radioID = uuidValue(forKey: "radioID", in: userInfo) {
        return .channelReply(radioID: radioID, channelIndex: channelIndex, text: replyText)
      }
      return nil

    case NotificationAction.markRead.rawValue:
      guard let messageID = uuidValue(forKey: "messageID", in: userInfo) else { return nil }
      if let contactID = uuidValue(forKey: "contactID", in: userInfo) {
        return .directMessageMarkAsRead(contactID: contactID, messageID: messageID)
      }
      if let channelIndex = channelIndexValue(in: userInfo),
         let radioID = uuidValue(forKey: "radioID", in: userInfo) {
        return .channelMarkAsRead(radioID: radioID, channelIndex: channelIndex, messageID: messageID)
      }
      if let sessionID = uuidValue(forKey: "sessionID", in: userInfo) {
        return .roomMarkAsRead(sessionID: sessionID, messageID: messageID)
      }
      return nil

    case UNNotificationDefaultActionIdentifier:
      let notificationType = userInfo["type"] as? String
      if notificationType == "reaction",
         let messageID = uuidValue(forKey: "messageID", in: userInfo) {
        return .reactionTap(
          contactID: uuidValue(forKey: "contactID", in: userInfo),
          channelIndex: channelIndexValue(in: userInfo),
          radioID: uuidValue(forKey: "radioID", in: userInfo),
          messageID: messageID
        )
      }
      if let contactID = uuidValue(forKey: "contactID", in: userInfo) {
        return notificationType == "newContact"
          ? .newContactTap(contactID: contactID)
          : .directMessageTap(contactID: contactID)
      }
      if let channelIndex = channelIndexValue(in: userInfo),
         let radioID = uuidValue(forKey: "radioID", in: userInfo) {
        return .channelTap(radioID: radioID, channelIndex: channelIndex)
      }
      if let sessionID = uuidValue(forKey: "sessionID", in: userInfo) {
        return .roomTap(sessionID: sessionID)
      }
      return nil

    default:
      return nil
    }
  }

  func shouldPresent(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
    if let contactID = Self.uuidValue(forKey: "contactID", in: userInfo),
       contactID == activeContactID {
      return []
    }
    if let channelIndex = Self.channelIndexValue(in: userInfo),
       let radioID = Self.uuidValue(forKey: "radioID", in: userInfo),
       channelIndex == activeChannelIndex,
       radioID == activeChannelRadioID {
      return []
    }
    if let sessionID = Self.uuidValue(forKey: "sessionID", in: userInfo),
       sessionID == activeRoomSessionID {
      return []
    }
    return [.banner, .sound, .badge]
  }

  static func registerCategories(stringProvider: (any NotificationStringProvider)? = nil) {
    let replyAction = UNTextInputNotificationAction(
      identifier: NotificationAction.reply.rawValue,
      title: stringProvider?.replyActionTitle ?? "Reply",
      options: [],
      textInputButtonTitle: stringProvider?.sendButtonTitle ?? "Send",
      textInputPlaceholder: stringProvider?.messagePlaceholder ?? "Message..."
    )

    let markReadAction = UNNotificationAction(
      identifier: NotificationAction.markRead.rawValue,
      title: stringProvider?.markAsReadActionTitle ?? "Mark as Read",
      options: []
    )

    let directMessageCategory = UNNotificationCategory(
      identifier: NotificationCategory.directMessage.rawValue,
      actions: [replyAction, markReadAction],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )

    let channelMessageCategory = UNNotificationCategory(
      identifier: NotificationCategory.channelMessage.rawValue,
      actions: [replyAction, markReadAction],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )

    let roomMessageCategory = UNNotificationCategory(
      identifier: NotificationCategory.roomMessage.rawValue,
      actions: [markReadAction],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )

    let reactionCategory = UNNotificationCategory(
      identifier: NotificationCategory.reaction.rawValue,
      actions: [],
      intentIdentifiers: [],
      options: []
    )

    let lowBatteryCategory = UNNotificationCategory(
      identifier: NotificationCategory.lowBattery.rawValue,
      actions: [],
      intentIdentifiers: [],
      options: []
    )

    let categories: Set<UNNotificationCategory> = [
      directMessageCategory,
      channelMessageCategory,
      roomMessageCategory,
      reactionCategory,
      lowBatteryCategory
    ]

    UNUserNotificationCenter.current().setNotificationCategories(categories)
  }

  static func postQuickReplyFailedNotification(
    contactName: String,
    contactID: UUID,
    stringProvider: (any NotificationStringProvider)? = nil
  ) async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    guard settings.authorizationStatus == .authorized else { return }
    let request = quickReplyFailedRequest(
      contactName: contactName,
      contactID: contactID,
      stringProvider: stringProvider
    )
    await addNotificationRequest(request)
  }

  static func postChannelQuickReplyFailedNotification(
    channelName: String,
    radioID: UUID,
    channelIndex: UInt8,
    stringProvider: (any NotificationStringProvider)? = nil
  ) async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    guard settings.authorizationStatus == .authorized else { return }
    let request = channelQuickReplyFailedRequest(
      channelName: channelName,
      radioID: radioID,
      channelIndex: channelIndex,
      stringProvider: stringProvider
    )
    await addNotificationRequest(request)
  }

  static func quickReplyFailedRequest(
    contactName: String,
    contactID: UUID,
    stringProvider: (any NotificationStringProvider)?
  ) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = stringProvider?.quickReplyFailedTitle ?? "Message Not Sent"
    content.body = stringProvider?.quickReplyFailedBody(conversationName: contactName)
      ?? "Your reply to \(contactName) couldn't be sent."
    content.sound = .default
    content.categoryIdentifier = NotificationCategory.directMessage.rawValue
    content.userInfo = [
      "contactID": contactID.uuidString,
      "type": "quickReplyFailed"
    ]

    return UNNotificationRequest(
      identifier: "quick-reply-failed-\(contactID.uuidString)-\(Date().timeIntervalSince1970)",
      content: content,
      trigger: nil
    )
  }

  static func channelQuickReplyFailedRequest(
    channelName: String,
    radioID: UUID,
    channelIndex: UInt8,
    stringProvider: (any NotificationStringProvider)?
  ) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = stringProvider?.quickReplyFailedTitle ?? "Message Not Sent"
    content.body = stringProvider?.quickReplyFailedBody(conversationName: channelName)
      ?? "Your reply to \(channelName) couldn't be sent."
    content.sound = .default
    content.userInfo = [
      "channelIndex": Int(channelIndex),
      "radioID": radioID.uuidString,
      "type": "channelQuickReplyFailed"
    ]

    return UNNotificationRequest(
      identifier: "channel-reply-failed-\(radioID.uuidString)-\(channelIndex)-\(Date().timeIntervalSince1970)",
      content: content,
      trigger: nil
    )
  }

  private static func addNotificationRequest(_ request: UNNotificationRequest) async {
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      routingLogger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  private nonisolated static func uuidValue(forKey key: String, in userInfo: [AnyHashable: Any]) -> UUID? {
    (userInfo[key] as? String).flatMap(UUID.init(uuidString:))
  }

  private nonisolated static func channelIndexValue(in userInfo: [AnyHashable: Any]) -> UInt8? {
    (userInfo["channelIndex"] as? Int).flatMap(UInt8.init(exactly:))
  }
}
