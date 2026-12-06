import SwiftUI

struct SupportSettingsSection: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme

  let isSidebar: Bool

  private enum Metrics {
    static let subtitleSpacing: CGFloat = 2
  }

  #if SIDELOAD
    private static let sponsorsURL = URL(string: "https://github.com/sponsors/Avi0n")!
  #else
    private var isSelectedInSidebar: Bool {
      isSidebar && appState.navigation.selectedSetting == .support
    }

    private var subtitle: String {
      appState.storeState.hasSupported
        ? L10n.Settings.Support.Row.supporterSubtitle
        : L10n.Settings.Support.Row.subtitle
    }
  #endif

  var body: some View {
    Section {
      #if SIDELOAD
        Link(destination: Self.sponsorsURL) {
          HStack {
            Label {
              VStack(alignment: .leading, spacing: Metrics.subtitleSpacing) {
                Text(L10n.Settings.Support.title)
                Text(L10n.Settings.Support.Row.sideloadSubtitle)
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
            } icon: {
              Image(systemName: "heart.fill")
                .foregroundStyle(.red)
            }
            Spacer()
            Image(systemName: "arrow.up.right")
              .font(.caption)
              .foregroundStyle(.tertiary)
          }
        }
        .foregroundStyle(.primary)
      #else
        SettingsDetailRow(detail: .support) {
          Label {
            VStack(alignment: .leading, spacing: Metrics.subtitleSpacing) {
              Text(L10n.Settings.Support.title)
              Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          } icon: {
            if isSelectedInSidebar {
              Image(systemName: "heart.fill")
            } else {
              Image(systemName: "heart.fill")
                .foregroundStyle(.red)
            }
          }
        }
      #endif
    }
    .themedRowBackground(theme, flatten: isSidebar)
  }
}
