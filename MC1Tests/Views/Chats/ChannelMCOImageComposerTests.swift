import Foundation
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing
import UIKit

@Suite("Channel MCOimg composer", .serialized)
@MainActor
struct ChannelMCOImageComposerTests {
  private let timeout: Duration = .seconds(3)
  private let sampleV4WithWhitespace =
    #" im4:S[wr7*}F]C)qzB$geYLC[N;DH"~MdZ4^Vt6D=N7y49>]XBco_wR|x(YYqbUgg4B[^yTy3+T|eLd(wioM?ttPFlwJS,<:BIP#671iF,s/H:SK`ICjcEfRTD5I#i|b&>%uXeKNrp8U~$fCAA"#

  @Test func `pasting v4 MCOimg exceeding text limit enables send and trims payload`() async throws {
    let harness = try makeWindowHarness(firmwareVersion: 11, nodeName: "TestNode")
    defer { harness.tearDown() }

    try await waitUntil(timeout: timeout, "composer should appear") {
      composer(in: harness.window) != nil
    }
    let field = try #require(composer(in: harness.window))
    field.insertText(sampleV4WithWhitespace)
    try await waitUntil(timeout: timeout, "text should reach binding") {
      harness.model.text == sampleV4WithWhitespace
    }

    let accepted = field.onSend?() == true
    #expect(accepted)
    let expected = sampleV4WithWhitespace.trimmingCharacters(in: .whitespacesAndNewlines)
    try await waitUntil(timeout: timeout, "payload should reach onSend") {
      harness.model.sentPayloads == [expected]
    }
  }

  @Test func `pasting v4 MCOimg on legacy firmware disables send`() async throws {
    let harness = try makeWindowHarness(firmwareVersion: 10, nodeName: "TestNode")
    defer { harness.tearDown() }

    try await waitUntil(timeout: timeout, "composer should appear") {
      composer(in: harness.window) != nil
    }
    let field = try #require(composer(in: harness.window))
    field.insertText(sampleV4WithWhitespace)
    try await waitUntil(timeout: timeout, "text should reach binding") {
      harness.model.text == sampleV4WithWhitespace
    }

    #expect(field.onSend?() == false)
    #expect(harness.model.sentPayloads.isEmpty)
  }

  @Test func `pasting damaged v4 MCOimg disables send`() async throws {
    let harness = try makeWindowHarness(firmwareVersion: 11, nodeName: "TestNode")
    defer { harness.tearDown() }

    try await waitUntil(timeout: timeout, "composer should appear") {
      composer(in: harness.window) != nil
    }
    let field = try #require(composer(in: harness.window))
    field.insertText("im4:!")
    try await waitUntil(timeout: timeout, "text should reach binding") {
      harness.model.text == "im4:!"
    }

    #expect(field.onSend?() == false)
    #expect(harness.model.sentPayloads.isEmpty)
  }

  private func makeWindowHarness(
    firmwareVersion: UInt8,
    nodeName: String
  ) throws -> WindowHarness {
    let radioID = UUID()
    let appState = try AppState(
      modelContainer: PersistenceStore.createContainer(inMemory: true),
      isPlaceholder: true
    )
    let device = DeviceDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0x11, count: ProtocolLimits.publicKeySize),
      nodeName: nodeName,
      firmwareVersion: firmwareVersion,
      firmwareVersionString: firmwareVersion >= 11 ? "1.15.0" : "1.14.0",
      manufacturerName: "Test",
      buildDate: "",
      maxContacts: 100,
      maxChannels: 8,
      frequency: 915_000,
      bandwidth: 250_000,
      spreadingFactor: 10,
      codingRate: 5,
      txPower: 20,
      maxTxPower: 22,
      latitude: 0,
      longitude: 0,
      blePin: 0,
      clientRepeat: false,
      pathHashMode: 0,
      manualAddContacts: false,
      autoAddConfig: 0,
      autoAddMaxHops: 0,
      multiAcks: 0,
      telemetryModeBase: 0,
      telemetryModeLoc: 0,
      telemetryModeEnv: 0,
      advertLocationPolicy: 0,
      lastConnected: Date(),
      lastContactSync: 0,
      isActive: true,
      ocvPreset: nil,
      customOCVArrayString: nil,
      connectionMethods: []
    )
    appState.connectionManager.setTestState(connectionState: .ready, connectedDevice: device)
    let channel = ChannelDTO(
      id: UUID(),
      radioID: radioID,
      index: 1,
      name: "General",
      secret: Data(repeating: 0x22, count: ProtocolLimits.channelSecretSize),
      isEnabled: true,
      lastMessageDate: nil,
      unreadCount: 0
    )
    let model = ChannelComposerModel()
    let controller = UIHostingController(
      rootView: ChannelComposerHarness(
        channel: channel,
        nodeNameByteCount: nodeName.utf8.count,
        model: model
      )
      .environment(\.appState, appState)
    )
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    return WindowHarness(appState: appState, model: model, window: window)
  }

  private func composer(in view: UIView) -> ChatComposerUITextView? {
    if let field = view as? ChatComposerUITextView { return field }
    for child in view.subviews {
      if let field = composer(in: child) { return field }
    }
    return nil
  }
}

@MainActor
private struct WindowHarness {
  let appState: AppState
  let model: ChannelComposerModel
  let window: UIWindow

  func tearDown() {
    window.rootViewController = nil
    window.isHidden = true
    window.windowScene = nil
    appState.shutdown()
  }
}

@Observable
@MainActor
private final class ChannelComposerModel {
  var text = ""
  var focusRequest = 0
  var sentPayloads: [String] = []
}

private struct ChannelComposerHarness: View {
  let channel: ChannelDTO
  let nodeNameByteCount: Int
  @Bindable var model: ChannelComposerModel

  var body: some View {
    ChatConversationInputBar(
      conversationType: .channel(channel),
      composingText: $model.text,
      focusRequest: $model.focusRequest,
      nodeNameByteCount: nodeNameByteCount,
      onSend: { text in
        model.sentPayloads.append(text)
        return true
      },
      onWillSend: {},
      onNotAdmitted: {}
    )
  }
}
