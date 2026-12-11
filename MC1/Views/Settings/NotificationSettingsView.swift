import SwiftUI
import UserNotifications

struct NotificationSettingsView: View {
  @Environment(\.appTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @State private var authorizationStatus: UNAuthorizationStatus?

  var body: some View {
    List {
      if let authorizationStatus {
        NotificationSettingsSection(
          authorizationStatus: authorizationStatus,
          onRequestAuthorization: {
            Task { await requestAuthorization() }
          }
        )
      }
    }
    .themedCanvas(theme)
    .navigationTitle(L10n.Settings.Notifications.header)
    .navigationBarTitleDisplayMode(.inline)
    .task(id: scenePhase) {
      guard scenePhase == .active || authorizationStatus == nil else { return }
      await refreshAuthorizationStatus()
    }
  }

  private func refreshAuthorizationStatus() async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    guard !Task.isCancelled else { return }
    authorizationStatus = settings.authorizationStatus
  }

  private func requestAuthorization() async {
    _ = try? await UNUserNotificationCenter.current()
      .requestAuthorization(options: [.alert, .sound, .badge])
    await refreshAuthorizationStatus()
  }
}
