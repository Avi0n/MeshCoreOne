import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import SwiftData
import SwiftUI
import Testing
import UIKit

@Suite("Channel info presentation", .serialized)
@MainActor
struct ChatChannelInfoPresentationTests {
  private static let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)

  @Test(arguments: [false, true])
  func `channel info reads the saved pin before opening and after offline reopen`(initialPin: Bool) async throws {
    let host = try Host(initialPin: initialPin)
    defer { host.tearDown() }
    let store = host.appState.connectionManager.persistenceStore
    try await store.saveChannel(host.channel)
    host.mount()
    try await host.waitForTitle()

    try await store.setChannelPinned(host.channel.id, isPinned: !initialPin)
    try await host.openInfo()
    try await host.expectPin(!initialPin)

    let pinSwitch = try #require(host.switches.first)
    pinSwitch.setOn(initialPin, animated: false)
    pinSwitch.sendActions(for: .valueChanged)
    try await waitUntil("Channel pin was not saved") {
      await (try? store.fetchChannel(id: host.channel.id))?.isPinned == initialPin
    }
    try await host.closeInfo()
    host.appState.connectionManager.setTestState(connectionState: .disconnected, connectedDevice: .some(nil))
    try await host.openInfo()
    try await host.expectPin(initialPin)
  }

  @Test
  func `opening Channel Info offline initializes a legacy Text Rules identity`() async throws {
    let host = try Host(initialPin: false, legacyChannel: true)
    defer { host.tearDown() }
    let store = host.appState.connectionManager.persistenceStore
    host.appState.connectionManager.setTestState(connectionState: .disconnected, connectedDevice: .some(nil))
    #expect(try await store.fetchChannel(id: host.channel.id)?.textRulesID == nil)

    host.mount()
    try await host.openInfo()

    let conversationID = try #require(try await store.fetchChannel(id: host.channel.id)?.textRulesID)
    try await store.setTextRulesOverride(
      .on, kind: .privateChannel, key: .init(radioID: host.channel.radioID, conversationID: conversationID)
    )
    try await host.closeInfo()
    try await host.openInfo()
    let reopened = try #require(try await store.fetchChannel(id: host.channel.id))
    #expect(reopened.textRulesID == conversationID)
    #expect(reopened.textRulesOverride == .on)
  }

  @Test
  func `Try Again after failed Clear Messages retries clearing messages and never deletes the channel`() async throws {
    let host = try Host(initialPin: false)
    defer { host.tearDown() }
    let store = host.appState.connectionManager.persistenceStore
    let transport = MockTransport()
    let session = MeshCoreSession(transport: transport)
    let services = ServiceContainer(session: session, dataStore: store, radioID: host.deviceDTO.radioID)
    host.appState.connectionManager.setTestState(
      connectionState: .ready,
      services: services,
      session: session,
      connectedDevice: .some(host.deviceDTO)
    )
    try await store.saveChannel(host.channel)
    let seededMessage = MessageDTO(from: Message(
      radioID: host.channel.radioID,
      channelIndex: host.channel.index,
      text: "Stay safe",
      timestamp: UInt32(Date().timeIntervalSince1970)
    ))
    try await store.saveMessage(seededMessage)
    await store.setDeleteMessagesForChannelFaultInjection {
      throw NSError(domain: "ChatChannelInfoPresentationTests", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "Simulated clear messages failure",
      ])
    }

    var clearedCount = 0
    var deletedCount = 0
    host.mountInfoSheet(
      onClearMessages: { clearedCount += 1 },
      onDelete: { deletedCount += 1 }
    )
    try await waitUntil("Channel info did not appear") {
      host.scrollListToBottom()
      return self.hostHasButton(L10n.Chats.Chats.ChannelInfo.clearMessagesButton, in: host)
    }

    try #require(host.activateButton(named: L10n.Chats.Chats.ChannelInfo.clearMessagesButton))
    try await host.confirmDestructiveDialog(actionTitle: L10n.Chats.Chats.ChannelInfo.clearMessagesButton)
    try await waitUntil("Try Again did not appear after clear error") {
      host.scrollListToBottom()
      return self.hostHasButton(L10n.Localizable.Common.tryAgain, in: host)
    }

    await store.setDeleteMessagesForChannelFaultInjection(nil)
    try #require(host.activateButton(named: L10n.Localizable.Common.tryAgain))
    try await waitUntil("onClearMessages did not fire on retry") { clearedCount == 1 }

    #expect(deletedCount == 0)
    #expect(try await store.fetchChannel(id: host.channel.id) != nil)
    #expect(try await store.fetchMessages(radioID: host.channel.radioID, channelIndex: host.channel.index).isEmpty)
    let sentFrames = await transport.sentData
    #expect(!sentFrames.contains { $0.first == CommandCode.setChannel.rawValue })
  }

  private func hostHasButton(_ title: String, in host: Host) -> Bool {
    host.descendantsInScene().contains {
      $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel?.contains(title) == true
    }
  }

  @MainActor
  private final class Host {
    let preferences = IsolatedUserDefaults()
    let appState: AppState
    let deviceDTO: DeviceDTO
    let channel: ChannelDTO
    let window: UIWindow
    private(set) var controller: UIViewController = .init()

    init(initialPin: Bool, legacyChannel: Bool = false) throws {
      let container = try PersistenceStore.createContainer(inMemory: true)
      let device = Device(publicKey: Data(repeating: 1, count: ProtocolLimits.publicKeySize), nodeName: "Radio")
      let model = Channel(
        radioID: device.radioID, index: 1, name: "General",
        secret: Data(repeating: 1, count: ProtocolLimits.channelSecretSize), isPinned: initialPin
      )
      if legacyChannel {
        model.textRulesID = nil
        let context = ModelContext(container)
        context.insert(device)
        context.insert(model)
        try context.save()
      }
      deviceDTO = DeviceDTO(from: device)
      channel = ChannelDTO(from: model)
      appState = AppState(modelContainer: container, isPlaceholder: true, defaults: preferences.defaults)
      appState.connectionManager.setTestState(connectionState: .ready, connectedDevice: .some(deviceDTO))
      appState.connectionManager.persistConnection(deviceID: deviceDTO.id, radioID: deviceDTO.radioID, deviceName: deviceDTO.nodeName)
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.frame = ChatChannelInfoPresentationTests.viewport
    }

    func mount() {
      let conversation = ChatConversationType.channel(channel)
      let root = NavigationStack {
        ChatConversationView(
          conversationType: conversation,
          draftEditor: appState.chatDraftEditor(for: conversation.draftConversationID)
        )
      }
      .environment(\.appState, appState)
      .environment(\.scenePhase, .active)
      controller = UIHostingController(rootView: root)
      window.rootViewController = controller
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
    }

    func mountInfoSheet(onClearMessages: @escaping () -> Void, onDelete: @escaping () -> Void) {
      let root = ChannelInfoSheet(
        channel: channel,
        onClearMessages: onClearMessages,
        onDelete: onDelete
      )
      .environment(\.appState, appState)
      .environment(\.scenePhase, .active)
      controller = UIHostingController(rootView: root)
      window.rootViewController = controller
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
    }

    func tearDown() {
      window.isHidden = true
      window.rootViewController = nil
      window.windowScene = nil
      appState.shutdown()
    }

    var switches: [UISwitch] {
      descendants(in: window).compactMap { $0 as? UISwitch }
    }

    func waitForTitle() async throws {
      try await waitUntil("The channel title did not appear") {
        self.window.layoutIfNeeded()
        return self.descendants(in: self.window).contains { object in
          object.accessibilityTraits.contains(.button) && object.accessibilityLabel?.contains(self.channel.name) == true
        }
      }
    }

    func openInfo() async throws {
      try await waitForTitle()
      try #require(activateButton(named: channel.name), "The channel title could not be activated")
      try await waitUntil("Channel info did not present") { self.switches.count == 1 }
    }

    func closeInfo() async throws {
      try #require(activateButton(named: L10n.Chats.Chats.Common.done), "Done could not be activated")
      try await waitUntil("Channel info did not dismiss") { self.controller.presentedViewController == nil }
    }

    func expectPin(_ expected: Bool) async throws {
      try await waitUntil("Channel info displayed the wrong pin") { self.switches.first?.isOn == expected }
    }

    func activateButton(named title: String) -> Bool {
      for object in descendantsInScene() where object.accessibilityTraits.contains(.button) {
        guard object.accessibilityLabel?.contains(title) == true else { continue }
        if let button = object as? UIButton {
          if button.allControlEvents.contains(.primaryActionTriggered) {
            button.performPrimaryAction()
          } else {
            button.sendActions(for: .touchUpInside)
          }
          return true
        }
        if object.accessibilityActivate() { return true }
      }
      return false
    }

    func scrollListToBottom() {
      window.layoutIfNeeded()
      for list in descendants(in: window).compactMap({ $0 as? UICollectionView }) {
        list.layoutIfNeeded()
        let bottomOffset = max(0, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
        list.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: false)
        list.layoutIfNeeded()
      }
      window.layoutIfNeeded()
    }

    func confirmDestructiveDialog(actionTitle: String) async throws {
      try await waitUntil("Confirmation dialog did not appear") {
        self.topPresentedAlertController() != nil
          && self.descendantsInScene().contains {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == actionTitle
          }
      }
      let alert = try #require(topPresentedAlertController())
      var activated = false
      for object in descendants(in: alert.view) where object.accessibilityTraits.contains(.button) {
        guard object.accessibilityLabel == actionTitle else { continue }
        if let control = object as? UIControl {
          control.performPrimaryAction()
          activated = true
          break
        }
        if object.accessibilityActivate() {
          activated = true
          break
        }
      }
      try #require(activated, "Could not activate confirmation button \(actionTitle)")
    }

    func descendantsInScene() -> [NSObject] {
      var results: [NSObject] = []
      let sceneWindows = window.windowScene?.windows ?? [window]
      for sceneWindow in sceneWindows {
        results.append(contentsOf: descendants(in: sceneWindow))
      }
      var presented = controller.presentedViewController
      while let current = presented {
        results.append(contentsOf: descendants(in: current.view))
        presented = current.presentedViewController
      }
      return results
    }

    private func topPresentedAlertController() -> UIAlertController? {
      let roots = ([controller.presentedViewController] + (window.windowScene?.windows.compactMap(\.rootViewController) ?? [])).compactMap(\.self)
      var latest: UIAlertController?
      for root in roots {
        var current: UIViewController? = root
        while let candidate = current {
          if let alert = candidate as? UIAlertController {
            latest = alert
          }
          current = candidate.presentedViewController
        }
      }
      return latest
    }

    private func descendants(in root: NSObject) -> [NSObject] {
      var visited: Set<ObjectIdentifier> = []
      var result: [NSObject] = []
      func walk(_ object: NSObject) {
        guard visited.insert(ObjectIdentifier(object)).inserted else { return }
        result.append(object)
        if let view = object as? UIView {
          view.subviews.forEach(walk)
        }
        let count = object.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
          for index in 0..<count {
            if let child = object.accessibilityElement(at: index) as? NSObject {
              walk(child)
            }
          }
        }
      }
      walk(root)
      return result
    }
  }
}
