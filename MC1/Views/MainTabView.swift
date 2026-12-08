import MC1Services
import SwiftUI

/// Keeps tab state alive while Nodes replaces navigation containers during resizing.
struct MainTabView: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @State private var showingDeviceSelection = false

  var body: some View {
    @Bindable var navigation = appState.navigation

    TabView(selection: $navigation.selectedTab) {
      Tab(L10n.Localizable.Tabs.chats, systemImage: "message.fill", value: AppTab.chats.rawValue) {
        ChatsView()
      }
      .badge(appState.services?.notificationService.badgeCount ?? 0)

      Tab(L10n.Localizable.Tabs.nodes, systemImage: "flipphone", value: AppTab.nodes.rawValue) {
        ContactsListView()
      }

      Tab(L10n.Localizable.Tabs.map, systemImage: "map.fill", value: AppTab.map.rawValue) {
        MapView()
      }

      Tab(L10n.Localizable.Tabs.tools, systemImage: "wrench.and.screwdriver", value: AppTab.tools.rawValue) {
        ToolsView()
      }

      Tab(L10n.Localizable.Tabs.settings, systemImage: "gear", value: AppTab.settings.rawValue) {
        SettingsView()
      }
    }
    .themedChrome(theme)
    .syncingPillOverlay(onDisconnectedTap: { showingDeviceSelection = true })
    .onChange(of: appState.navigation.selectedTab) { _, newTab in
      if newTab != AppTab.chats.rawValue {
        appState.meshSeqPlaybackController.stop()
      }
      if appState.navigation.pendingDeviceMenuTipDonation, appState.navigation.isOnValidTabForDeviceMenuTip {
        Task {
          await appState.donateDeviceMenuTipIfOnValidTab()
        }
      }
    }
    .errorAlert(Binding(
      get: { appState.meshSeqPlaybackController.errorMessage },
      set: { appState.meshSeqPlaybackController.errorMessage = $0 }
    ))
    .onChange(of: appState.connectedDevice) { _, newDevice in
      // Status-menu disconnect does not fire onConnectionLost; radio-to-radio
      // switches use clearPerRadioSelection instead.
      clearDeviceSettingsIfImportEnded(device: newDevice)
    }
    .onChange(of: appState.connectionManager.identityRebuildUnpublished) { _, _ in
      clearDeviceSettingsIfImportEnded(device: appState.connectedDevice)
    }
    .sheet(isPresented: $showingDeviceSelection, onDismiss: {
      appState.handleDeviceSelectionSheetDismissed()
    }) {
      DeviceSelectionSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
  }

  /// `identityRebuildUnpublished` is not a disconnect, so a nil device keeps the open route.
  private func clearDeviceSettingsIfImportEnded(device: DeviceDTO?) {
    guard device == nil, !appState.connectionManager.identityRebuildUnpublished else { return }
    appState.navigation.clearPerDeviceSelection(
      preservingConnection: appState.connectionLinkSwitch?.target != nil
    )
  }
}
