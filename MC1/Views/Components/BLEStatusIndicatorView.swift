import MC1Services
import OSLog
import SwiftUI
import TipKit

private let logger = Logger(subsystem: "com.mc1", category: "BLEStatus")

/// BLE connection status indicator for toolbar display
/// Shows connection state via color-coded icon with menu details
struct BLEStatusIndicatorView: View {
  @Environment(\.appState) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @State private var showingDeviceSelection = false
  @State private var isSendingAdvert = false
  @State private var successFeedbackTrigger = false
  @State private var errorFeedbackTrigger = false

  private let deviceMenuTip = DeviceMenuTip()

  /// One always-present Menu, never an if/else between a Menu and a Button: SwiftUI
  /// gives a branch's two arms distinct identities, so toggling on connection state
  /// rebuilds the hosted toolbar item mid-update and trips a graph re-entrancy crash
  /// on iOS 26. Varying only the label and menu content by value updates it in place.
  var body: some View {
    ToolbarMenu(accessibilityLabel: accessibilityLabel) {
      menuContent
    } label: {
      // Overflow uses the title; iconOnly keeps the bar glyph-only.
      Label {
        Text(accessibilityLabel)
      } icon: {
        StatusIcon(iconName: iconName, iconColor: iconColor, isAnimating: isAnimating)
      }
      .labelStyle(.iconOnly)
      .tint(iconColor)
    }
    .popoverTip(deviceMenuTip)
    .sensoryFeedback(.success, trigger: successFeedbackTrigger)
    .sensoryFeedback(.error, trigger: errorFeedbackTrigger)
    .accessibilityHint(L10n.Settings.BleStatus.AccessibilityHint.connected)
    .onChange(of: appState.connectedDevice != nil, initial: true) { _, isConnected in
      DeviceMenuTip.isConnected = isConnected
    }
    .sheet(isPresented: $showingDeviceSelection, onDismiss: {
      appState.handleDeviceSelectionSheetDismissed()
    }) {
      DeviceSelectionSheet()
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
  }

  // MARK: - Menu Content

  @ViewBuilder
  private var menuContent: some View {
    if let activity = appState.connectionManager.connectionActivity {
      let isConnected = appState.connectionState.isConnected
      Section(activity.accessibilityValue) {
        if let device = appState.connectedDevice {
          if device.clientRepeat {
            Label(L10n.Settings.BleStatus.repeatModeActive, systemImage: "repeat")
              .foregroundStyle(AppColors.Radio.repeatMode)
          }
          if let battery = appState.batteryMonitor.deviceBattery {
            let ocvArray = appState.batteryMonitor.activeBatteryOCVArray(for: appState.connectedDevice)
            Label(
              "\(battery.percentage(using: ocvArray))% (\(battery.voltage, format: .number.precision(.fractionLength(2)))v)",
              systemImage: battery.iconName(using: ocvArray)
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .tint(.secondary)
          }
        }

        if isConnected {
          changeDeviceButton
        }

        Button(role: isConnected ? .destructive : nil) {
          logger.info("Disconnect tapped in BLE status menu")
          Task {
            await appState.disconnect(requestID: activity.requestID, reason: .statusMenuDisconnectTap)
          }
        } label: {
          Label(activity.stopTitle, systemImage: "eject")
        }
        .tint(isConnected ? Color(.systemRed) : nil)

        if !isConnected {
          changeDeviceButton
        }
      }

      if appState.connectedDevice != nil {
        Section {
          Button {
            sendAdvert(flood: false)
          } label: {
            Label(L10n.Settings.BleStatus.sendZeroHopAdvert, systemImage: "dot.radiowaves.right")
          }
          .radioDisabled(for: appState.connectionState, or: isSendingAdvert)
          .accessibilityHint(L10n.Settings.BleStatus.SendZeroHopAdvert.hint)

          Button {
            sendAdvert(flood: true)
          } label: {
            Label(L10n.Settings.BleStatus.sendFloodAdvert, systemImage: "dot.radiowaves.left.and.right")
          }
          .radioDisabled(for: appState.connectionState, or: isSendingAdvert)
          .accessibilityHint(L10n.Settings.BleStatus.SendFloodAdvert.hint)
        }

        Section {
          Button {
            appState.navigation.navigateToSetting(.advanced)
          } label: {
            Label(L10n.Settings.AdvancedSettings.title, systemImage: "gearshape")
          }
        }
      }
    } else {
      Button {
        showingDeviceSelection = true
      } label: {
        Label(L10n.Settings.Device.connect, systemImage: "antenna.radiowaves.left.and.right")
      }
    }
  }

  private var changeDeviceButton: some View {
    Button {
      showingDeviceSelection = true
    } label: {
      Label(L10n.Settings.BleStatus.changeDevice, systemImage: "flipphone")
    }
  }

  private var accessibilityLabel: String {
    let value = appState.connectionManager.connectionActivity?.accessibilityValue ?? statusTitle
    return L10n.Settings.BleStatus.accessibilityValue(L10n.Settings.BleStatus.accessibilityLabel, value)
  }

  // MARK: - Computed Properties

  private var iconName: String {
    switch appState.connectionState {
    case .disconnected:
      "antenna.radiowaves.left.and.right.slash"
    case .connecting, .connected, .syncing, .ready:
      "antenna.radiowaves.left.and.right"
    }
  }

  private var iconColor: Color {
    if appState.connectedDevice?.clientRepeat == true {
      return AppColors.Radio.repeatMode
    }
    switch appState.connectionState {
    case .disconnected:
      return .secondary
    case .connecting, .connected, .syncing:
      return AppColors.Radio.connecting
    case .ready:
      return AppColors.Radio.ready
    }
  }

  private var isAnimating: Bool {
    appState.connectionState == .connecting && !reduceMotion && scenePhase == .active
  }

  private var statusTitle: String {
    if let activity = appState.connectionManager.connectionActivity { return activity.statusTitle }
    return switch appState.connectionState {
    case .disconnected:
      L10n.Settings.BleStatus.Status.disconnected
    case .connecting:
      L10n.Settings.BleStatus.Status.connecting
    case .connected:
      L10n.Settings.BleStatus.Status.connected
    case .syncing:
      L10n.Settings.BleStatus.Status.syncing
    case .ready:
      L10n.Settings.BleStatus.Status.ready
    }
  }

  // MARK: - Actions

  private func sendAdvert(flood: Bool) {
    guard !isSendingAdvert else { return }
    isSendingAdvert = true

    Task {
      do {
        try await appState.sendSelfAdvert(flood: flood)
        successFeedbackTrigger.toggle()
      } catch {
        logger.error("Failed to send advert (flood=\(flood)): \(error.localizedDescription)")
        errorFeedbackTrigger.toggle()
      }
      isSendingAdvert = false
    }
  }
}

// MARK: - Status Icon

private struct StatusIcon: View {
  let iconName: String
  let iconColor: Color
  let isAnimating: Bool

  var body: some View {
    Image(systemName: iconName)
      .foregroundStyle(iconColor)
      .tint(iconColor)
      .symbolEffect(.pulse, isActive: isAnimating)
  }
}

#Preview("Disconnected") {
  NavigationStack {
    Text("Content")
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          BLEStatusIndicatorView()
        }
      }
  }
  .environment(\.appState, AppState())
}
