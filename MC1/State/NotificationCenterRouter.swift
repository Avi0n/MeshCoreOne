import Foundation
import MC1Services
import UserNotifications

@MainActor
final class NotificationCenterRouter: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
  private static let maxPendingActions = 16

  private weak var appState: AppState?
  private var pendingActions: [NotificationUserAction] = []
  private var drainTask: Task<Void, Never>?

  func adopt(_ appState: AppState) {
    self.appState = appState
    drainTask?.cancel()
    guard !pendingActions.isEmpty else {
      drainTask = nil
      return
    }
    drainTask = Task { [weak self] in
      await self?.drainPendingQueue()
    }
  }

  func waitForPendingActions() async {
    await drainTask?.value
  }

  private func drainPendingQueue() async {
    while !pendingActions.isEmpty {
      guard !Task.isCancelled, let appState else { return }
      let action = pendingActions.removeFirst()
      await appState.handleNotificationAction(action)
    }
  }

  func handleWillPresent(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
    appState?.services?.notificationService.shouldPresent(userInfo: userInfo)
      ?? [.banner, .sound, .badge]
  }

  func handleAction(_ action: NotificationUserAction) async {
    guard let appState else {
      if pendingActions.count >= Self.maxPendingActions {
        pendingActions.removeFirst()
      }
      pendingActions.append(action)
      return
    }
    if let drainTask {
      await drainTask.value
    }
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
