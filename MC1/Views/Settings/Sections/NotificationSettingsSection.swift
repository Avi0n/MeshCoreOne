import MC1Services
import SwiftUI
import UserNotifications

/// Notification toggle settings
struct NotificationSettingsSection: View {
  @Environment(\.appTheme) private var theme
  @Environment(\.openURL) private var openURL
  @State private var preferences = NotificationPreferencesStore()

  let authorizationStatus: UNAuthorizationStatus
  let onRequestAuthorization: () -> Void

  var body: some View {
    switch authorizationStatus {
    case .notDetermined:
      enableSection
    case .denied:
      deniedSection
    default:
      messagesSection(preferences)
      discoverySection(preferences)
      radioSection(preferences)
    }
  }

  private var enableSection: some View {
    Section {
      Button(action: onRequestAuthorization) {
        TintedLabel(L10n.Settings.Notifications.enable, systemImage: "bell.badge")
      }
    }
    .themedRowBackground(theme)
  }

  private var deniedSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 8) {
        Label(L10n.Settings.Notifications.disabled, systemImage: "bell.slash")
          .foregroundStyle(.secondary)

        Button(L10n.Settings.Notifications.openSettings) {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
          }
        }
        .font(.subheadline)
      }
    }
    .themedRowBackground(theme)
  }

  private func messagesSection(_ preferences: NotificationPreferencesStore) -> some View {
    @Bindable var preferences = preferences
    return Section {
      Toggle(isOn: $preferences.contactMessagesEnabled) {
        TintedLabel(L10n.Settings.Notifications.contactMessages, systemImage: "message")
      }
      Toggle(isOn: $preferences.channelMessagesEnabled) {
        TintedLabel(L10n.Settings.Notifications.channelMessages, systemImage: "person.3")
      }
      Toggle(isOn: $preferences.roomMessagesEnabled) {
        TintedLabel(L10n.Settings.Notifications.roomMessages, systemImage: "bubble.left.and.bubble.right")
      }
      Toggle(isOn: $preferences.reactionNotificationsEnabled) {
        TintedLabel(L10n.Settings.Notifications.reactions, systemImage: "face.smiling")
      }
    } header: {
      Text(L10n.Settings.Notifications.Messages.header)
    }
    .themedRowBackground(theme)
  }

  private func discoverySection(_ preferences: NotificationPreferencesStore) -> some View {
    @Bindable var preferences = preferences
    return Section {
      Toggle(isOn: Binding(
        get: { preferences.newContactDiscoveredEnabled },
        set: { newValue in
          withAnimation { preferences.newContactDiscoveredEnabled = newValue }
        }
      )) {
        TintedLabel(L10n.Settings.Notifications.newContactDiscovered, systemImage: "person.badge.plus")
      }
      if preferences.newContactDiscoveredEnabled {
        Toggle(isOn: $preferences.discoveryContactEnabled) {
          TintedLabel(L10n.Settings.Notifications.discoveryCompanionsAndSensors, systemImage: "person")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 52, bottom: 0, trailing: 20))
        Toggle(isOn: $preferences.discoveryRepeaterEnabled) {
          TintedLabel(L10n.Settings.Notifications.discoveryRepeater, systemImage: "antenna.radiowaves.left.and.right")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 52, bottom: 0, trailing: 20))
        Toggle(isOn: $preferences.discoveryRoomEnabled) {
          TintedLabel(L10n.Settings.Notifications.discoveryRoom, systemImage: "door.left.hand.open")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 52, bottom: 0, trailing: 20))
      }
    } header: {
      Text(L10n.Settings.Notifications.Discovery.header)
    }
    .themedRowBackground(theme)
  }

  private func radioSection(_ preferences: NotificationPreferencesStore) -> some View {
    @Bindable var preferences = preferences
    return Section {
      Toggle(isOn: Binding(
        get: { preferences.lowBatteryEnabled },
        set: { newValue in
          withAnimation { preferences.lowBatteryEnabled = newValue }
        }
      )) {
        TintedLabel(L10n.Settings.Notifications.lowBattery, systemImage: "battery.25")
      }
      if preferences.lowBatteryEnabled {
        Picker(L10n.Settings.Notifications.lowBatteryThreshold, selection: $preferences.lowBatteryThreshold) {
          ForEach(LowBatteryAlertPolicy.allowedThresholds, id: \.self) { threshold in
            Text(threshold, format: .percent).tag(threshold)
          }
        }
        .pickerStyle(.menu)
      }
    } header: {
      Text(L10n.Settings.Radio.header)
    } footer: {
      Text(lowBatteryFooter(enabled: preferences.lowBatteryEnabled, threshold: preferences.lowBatteryThreshold))
    }
    .themedRowBackground(theme)
  }

  private func lowBatteryFooter(enabled: Bool, threshold: Int) -> String {
    guard enabled else {
      return L10n.Settings.Notifications.LowBatteryFooter.off
    }
    let chosen = threshold.formatted(.percent)
    if threshold == LowBatteryAlertPolicy.criticalFloor {
      return L10n.Settings.Notifications.LowBatteryFooter.singleAlert(chosen)
    }
    let floor = LowBatteryAlertPolicy.criticalFloor.formatted(.percent)
    return L10n.Settings.Notifications.LowBatteryFooter.twoAlerts(chosen, floor)
  }
}
