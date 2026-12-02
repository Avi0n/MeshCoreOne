@testable import MC1
@testable import MC1Services
@testable import MeshCore
import SwiftUI
import Testing

@Suite("LocationSettingsSection", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct LocationSettingsSectionTests {
  private struct HostView: View {
    let appState: AppState
    @State var showingLocationPicker = false

    var body: some View {
      Form {
        LocationSettingsSection(showingLocationPicker: $showingLocationPicker)
      }
      .environment(\.appState, appState)
    }
  }

  @Test
  func `opening LocationSettingsSection on hardware GPS radio with share policy sends no BLE writes`() async throws {
    let suite = "LocationSettingsSectionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let appState = AppState(defaults: defaults)
    defer { appState.shutdown() }

    let deviceID = UUID()
    let radioID = UUID()
    let radio = ConnectionTestRadioTransport()
    await radio.setResponsePackets(
      for: .getCustomVars,
      packets: [makeCustomVarsPacket("gps:1")]
    )
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    defer { Task { await session.stop() } }

    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    let device = DeviceDTO(from: Device(
      id: deviceID,
      radioID: radioID,
      publicKey: Data(repeating: 0x31, count: ProtocolLimits.publicKeySize),
      nodeName: "FieldGPS",
      advertLocationPolicy: AdvertLocationPolicy.share.rawValue
    ))
    let preferenceStore = DevicePreferenceStore(userDefaults: defaults)
    preferenceStore.setAutoUpdateLocationEnabled(true, radioID: device.radioID)
    preferenceStore.setGPSSource(.device, radioID: device.radioID)

    appState.connectionManager.setTestState(
      connectionState: .ready,
      services: services,
      session: session,
      connectedDevice: device
    )

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844),
      root: HostView(appState: appState)
    )
    defer { host.close() }
    host.layout()

    try await waitUntil("LocationSettingsSection should read custom vars on appear") {
      await radio.sentData.contains { $0.first == CommandCode.getCustomVars.rawValue }
    }
    try await Task.sleep(for: .milliseconds(100))

    let sent = await radio.sentData
    #expect(!sent.contains { $0.first == CommandCode.setOtherParams.rawValue })
    #expect(!sent.contains { $0.first == CommandCode.setCustomVar.rawValue })
    #expect(appState.connectedDevice?.advertLocationPolicyMode == .share)
  }

  private func makeCustomVarsPacket(_ pairs: String) -> Data {
    Data([ResponseCode.customVars.rawValue]) + Data(pairs.utf8)
  }
}
