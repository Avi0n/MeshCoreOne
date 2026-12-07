import MC1Services
import SwiftUI

/// Entry row in Advanced settings for telemetry sharing permissions.
struct TelemetrySettingsSection: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme

  private var summaryText: String {
    TelemetrySettingsSummary(modes: appState.connectedDevice?.telemetryModes).localizedText
  }

  var body: some View {
    Section {
      NavigationLink(value: SettingsSubpage.telemetry) {
        VStack(alignment: .leading, spacing: 2) {
          Text(L10n.Settings.Telemetry.open)
          Text(summaryText)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    } header: {
      Text(L10n.Settings.Telemetry.header)
    }
    .themedRowBackground(theme)
  }
}
