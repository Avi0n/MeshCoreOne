import SwiftUI

/// Section for managing the device's cryptographic identity
struct DeviceIdentitySection: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  let isConfigImportApplying: Bool
  let onImportKey: () -> Void
  let onRegenerateIdentity: () -> Void

  var body: some View {
    Section {
      Button {
        onImportKey()
      } label: {
        Label(L10n.Settings.ImportKey.title, systemImage: "square.and.arrow.down")
      }
      .radioDisabled(for: appState.connectionState)
      .disabled(isConfigImportApplying)

      Button {
        onRegenerateIdentity()
      } label: {
        Label(L10n.Settings.RegenerateIdentity.title, systemImage: "arrow.triangle.2.circlepath")
      }
      .radioDisabled(for: appState.connectionState)
      .disabled(isConfigImportApplying)
    } header: {
      Text(L10n.Settings.RegenerateIdentity.header)
    }
    .themedRowBackground(theme)
  }
}
