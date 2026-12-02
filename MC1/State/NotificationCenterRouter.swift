import Foundation
import MC1Services
import UserNotifications

@MainActor
final class NotificationCenterRouter: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
  private weak var appState: AppState?

  func adopt(_ appState: AppState) {
    self.appState = appState
  }

  func handleWillPresent(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
    appState?.services?.notificationService.shouldPresent(userInfo: userInfo)
      ?? [.banner, .sound, .badge]
  }

  func handleAction(_ action: NotificationUserAction) async {
    guard let appState else { return }
    await appState.handleNotificationAction(action)
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    handleWillPresent(userInfo: notification.request.content.userInfo)
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse
  ) async {
    guard let action = NotificationService.parseResponse(
      actionIdentifier: response.actionIdentifier,
      userInfo: response.notification.request.content.userInfo,
      userText: (response as? UNTextInputNotificationResponse)?.userText
    ) else {
      return
    }
    await handleAction(action)
  }
}
