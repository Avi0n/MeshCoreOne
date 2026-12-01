@testable import MC1
import SwiftUI
import Testing
import UIKit

@Suite("SyncingPillView Tests")
struct SyncingPillViewTests {
  @Test
  func `Connecting state shows correct text and icon`() {
    let state = StatusPillState.connecting
    #expect(state.displayText == L10n.Localizable.Common.Status.connecting)
    #expect(state.systemImageName == "arrow.trianglehead.2.clockwise")
    #expect(state.isFailure == false)
    #expect(state.textColor == .primary)
  }

  @Test
  func `Syncing state shows correct text and icon`() {
    let state = StatusPillState.syncing
    #expect(state.displayText == L10n.Localizable.Common.Status.syncing)
    #expect(state.systemImageName == "arrow.trianglehead.2.clockwise")
    #expect(state.isFailure == false)
    #expect(state.textColor == .primary)
  }

  @Test
  func `Ready state shows correct text and icon`() {
    let state = StatusPillState.ready
    #expect(state.displayText == L10n.Localizable.Common.Status.ready)
    #expect(state.systemImageName == "checkmark.circle")
    #expect(state.isFailure == false)
    #expect(state.textColor == .primary)
  }

  @Test
  func `Disconnected state shows orange warning icon and text`() {
    let state = StatusPillState.disconnected
    #expect(state.displayText == L10n.Localizable.Common.Status.disconnected)
    #expect(state.systemImageName == "exclamationmark.triangle")
    #expect(state.isFailure == false)
    #expect(state.textColor == .orange)
  }

  @Test
  func `Failed state shows red text and failure icon with custom message`() {
    let message = "Sync failed"
    let state = StatusPillState.failed(message: message)
    #expect(state.displayText == message)
    #expect(state.systemImageName == "exclamationmark.triangle.fill")
    #expect(state.isFailure == true)
    #expect(state.textColor == .red)
  }

  @Test
  func `Hidden state shows empty text and no icon`() {
    let state = StatusPillState.hidden
    #expect(state.displayText == "")
    #expect(state.systemImageName == "")
    #expect(state.isFailure == false)
    #expect(state.textColor == .primary)
  }

  @Test
  func `busy progress title stays on Connecting while hidden or disconnected`() {
    #expect(StatusPillState.hidden.busyProgressTitle == L10n.Localizable.Common.Status.connecting)
    #expect(StatusPillState.disconnected.busyProgressTitle == L10n.Localizable.Common.Status.connecting)
  }

  @Test
  func `busy progress title matches the pill for every other state`() {
    let states: [StatusPillState] = [
      .connecting,
      .reconnecting,
      .waitingToReconnect,
      .syncing,
      .syncingMessages,
      .ready,
      .failed(message: L10n.Localizable.StatusPill.syncFailed),
    ]
    for state in states {
      #expect(state.busyProgressTitle == state.displayText)
    }
  }
}

private final class FixedHeightTabBar: UITabBar {
  override func sizeThatFits(_ size: CGSize) -> CGSize {
    CGSize(width: size.width, height: 44)
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: 44)
  }
}

@Suite("SyncingPillPlacement")
struct SyncingPillPlacementTests {
  private let overlayHeight: CGFloat = 1180

  @Test
  func `missing tab bar keeps the compact top gap`() {
    let padding = SyncingPillPlacement.topPadding(
      tabBarFrameInOverlay: nil,
      overlayHeight: overlayHeight
    )
    #expect(padding == SyncingPillPlacement.contentGap)
  }

  @Test
  func `bottom tab bar keeps the compact top gap`() {
    let bottomBar = CGRect(x: 0, y: 1100, width: 820, height: 50)
    let padding = SyncingPillPlacement.topPadding(
      tabBarFrameInOverlay: bottomBar,
      overlayHeight: overlayHeight
    )
    #expect(padding == SyncingPillPlacement.contentGap)
  }

  @Test
  func `top tab bar sits the pill below the bar`() {
    let topBar = CGRect(x: 0, y: 32, width: 820, height: 44)
    let padding = SyncingPillPlacement.topPadding(
      tabBarFrameInOverlay: topBar,
      overlayHeight: overlayHeight
    )
    #expect(padding == 32 + 44 + SyncingPillPlacement.contentGap)
  }

  @Test
  func `full-screen chrome is not treated as a top tab bar`() {
    let chrome = CGRect(x: 0, y: 0, width: 820, height: overlayHeight)
    let padding = SyncingPillPlacement.topPadding(
      tabBarFrameInOverlay: chrome,
      overlayHeight: overlayHeight
    )
    #expect(padding == SyncingPillPlacement.contentGap)
  }

  @Test
  @MainActor
  func `bottom tab bar does not infer a top bar`() {
    let window = makeWindow(size: CGSize(width: 400, height: 800))
    defer { release(window) }
    let root = UIView(frame: window.bounds)
    window.addSubview(root)
    let bar = UITabBar(frame: CGRect(x: 0, y: 751, width: 400, height: 49))
    bar.autoresizingMask = []
    root.addSubview(bar)
    let decoy = UIView(frame: CGRect(x: 0, y: 8, width: 300, height: 44))
    root.addSubview(decoy)
    let overlay = UIView(frame: window.bounds)
    root.addSubview(overlay)

    #expect(SyncingPillPlacement.topTabBarFrame(in: overlay) == nil)
  }

  @Test
  @MainActor
  func `top tab bar frame is returned`() {
    let window = makeWindow(size: CGSize(width: 400, height: 800))
    defer { release(window) }
    let root = UIView(frame: window.bounds)
    window.addSubview(root)
    let bar = FixedHeightTabBar(frame: CGRect(x: 0, y: 8, width: 400, height: 44))
    bar.autoresizingMask = []
    root.addSubview(bar)
    bar.frame = CGRect(x: 0, y: 8, width: 400, height: 44)
    let overlay = UIView(frame: window.bounds)
    root.addSubview(overlay)

    let frame = SyncingPillPlacement.topTabBarFrame(in: overlay)
    #expect(frame == bar.convert(bar.bounds, to: overlay))
  }

  @Test
  @MainActor
  func `a wide short view is inferred when no tab bar exists`() {
    let window = makeWindow(size: CGSize(width: 400, height: 800))
    defer { release(window) }
    let root = UIView(frame: window.bounds)
    window.addSubview(root)
    let decoy = UIView(frame: CGRect(x: 0, y: 8, width: 300, height: 44))
    root.addSubview(decoy)
    let overlay = UIView(frame: window.bounds)
    root.addSubview(overlay)

    #expect(SyncingPillPlacement.topTabBarFrame(in: overlay) == decoy.convert(decoy.bounds, to: overlay))
  }

  @MainActor
  private func makeWindow(size: CGSize) -> UIWindow {
    let frame = CGRect(origin: .zero, size: size)
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
      window = UIWindow(windowScene: scene)
      window.frame = frame
    } else {
      window = UIWindow(frame: frame)
    }
    window.isHidden = false
    return window
  }

  @MainActor
  private func release(_ window: UIWindow) {
    window.isHidden = true
    window.windowScene = nil
  }

  @Test
  func `zero overlay height keeps the compact top gap`() {
    let topBar = CGRect(x: 0, y: 32, width: 820, height: 44)
    let padding = SyncingPillPlacement.topPadding(
      tabBarFrameInOverlay: topBar,
      overlayHeight: 0
    )
    #expect(padding == SyncingPillPlacement.contentGap)
  }
}

@Suite("SyncingPillOverlay Lifecycle", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct SyncingPillOverlayLifecycleTests {
  private enum Layout {
    static let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
    static let pollStep = Duration.milliseconds(25)
    static let waitTimeout: TimeInterval = 3
    static let settleDelay = Duration.milliseconds(500)
  }

  private struct OverlayHostView: View {
    let appState: AppState

    var body: some View {
      Color.clear
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .syncingPillOverlay(onDisconnectedTap: {})
        .environment(\.appState, appState)
        .environment(\.scenePhase, .active)
    }
  }

  private struct WindowHost {
    let window: UIWindow
    let controller: UIHostingController<OverlayHostView>
    let previousKeyWindow: UIWindow?

    @MainActor
    func tearDown() {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }
  }

  @Test
  func `launch hidden does not mount pill and syncing mounts then unmounts back to baseline`() async throws {
    let appState = AppState()
    let host = try mount(appState: appState)
    defer { host.tearDown() }

    try await Task.sleep(for: Layout.pollStep)
    host.window.layoutIfNeeded()
    let baselineLayers = recursiveLayerCount(in: host.controller.view.layer)
    #expect(!accessibilityLabels(in: host.window).contains(StatusPillState.syncing.displayText))

    appState.connectionUI.simulateSyncStarted()
    try await waitUntil {
      host.window.layoutIfNeeded()
      return accessibilityLabels(in: host.window).contains(StatusPillState.syncing.displayText)
        && recursiveLayerCount(in: host.controller.view.layer) > baselineLayers
    }

    appState.connectionUI.simulateSyncEnded()
    try await waitUntil {
      host.window.layoutIfNeeded()
      return !accessibilityLabels(in: host.window).contains(StatusPillState.syncing.displayText)
        && recursiveLayerCount(in: host.controller.view.layer) <= baselineLayers
    }
  }

  @Test
  func `mid-exit interruption keeps new pill state mounted`() async throws {
    let appState = AppState()
    let host = try mount(appState: appState)
    defer { host.tearDown() }

    appState.connectionUI.simulateSyncStarted()
    try await waitUntil {
      host.window.layoutIfNeeded()
      return accessibilityLabels(in: host.window).contains(StatusPillState.syncing.displayText)
    }

    appState.connectionUI.simulateSyncEnded()
    try await Task.sleep(for: Layout.pollStep)
    appState.connectionUI.showSyncFailedPill()

    let failedLabel = StatusPillState.failed(message: L10n.Localizable.StatusPill.syncFailed).displayText
    try await Task.sleep(for: Layout.settleDelay)
    try await waitUntil {
      host.window.layoutIfNeeded()
      return accessibilityLabels(in: host.window).contains(failedLabel)
    }
  }

  private func mount(appState: AppState) throws -> WindowHost {
    let scene = try #require(
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
        ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let previousKeyWindow = scene.keyWindow
    let controller = UIHostingController(rootView: OverlayHostView(appState: appState))
    let window = UIWindow(windowScene: scene)
    window.frame = Layout.viewport
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    return WindowHost(window: window, controller: controller, previousKeyWindow: previousKeyWindow)
  }

  private func recursiveLayerCount(in layer: CALayer) -> Int {
    guard let sublayers = layer.sublayers else { return 1 }
    return 1 + sublayers.reduce(0) { $0 + recursiveLayerCount(in: $1) }
  }

  private func accessibilityLabels(in root: NSObject) -> [String] {
    var labels: [String] = []
    var stack: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while let node = stack.popLast() {
      guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
      if let label = node.accessibilityLabel, !label.isEmpty {
        labels.append(label)
      }
      if let elements = node.accessibilityElements as? [NSObject], !elements.isEmpty {
        stack.append(contentsOf: elements)
      } else {
        let count = node.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
          for index in 0..<count {
            if let child = node.accessibilityElement(at: index) as? NSObject {
              stack.append(child)
            }
          }
        }
      }
      if let view = node as? UIView {
        stack.append(contentsOf: view.subviews)
      }
    }
    return labels
  }

  private func waitUntil(condition: @MainActor () -> Bool) async throws {
    let deadline = Date(timeIntervalSinceNow: Layout.waitTimeout)
    while Date() < deadline {
      if condition() { return }
      try await Task.sleep(for: Layout.pollStep)
    }
    #expect(condition())
  }
}
