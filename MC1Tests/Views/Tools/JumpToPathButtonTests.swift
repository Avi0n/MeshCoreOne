@testable import MC1
import SwiftUI
import Testing
import UIKit

@Observable
@MainActor
private final class JumpToPathHarnessModel {
  var isVisible = false
}

@Suite("JumpToPathButton Lifecycle", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct JumpToPathButtonTests {
  private enum Layout {
    static let viewport = CGRect(x: 0, y: 0, width: 390, height: 240)
    static let settleDelay = Duration.milliseconds(50)
  }

  private struct HostView: View {
    let model: JumpToPathHarnessModel

    var body: some View {
      Color.clear
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
          JumpToPathButton(isVisible: model.isVisible, onTap: {})
            .padding(.bottom)
        }
        .environment(\.scenePhase, .active)
    }
  }

  @Test
  func `hidden button stays unmounted and unmounts back to baseline after hiding`() async throws {
    let model = JumpToPathHarnessModel()
    let host = try HostedWindow(frame: Layout.viewport, root: HostView(model: model))
    defer { host.close() }

    try await Task.sleep(for: Layout.settleDelay)
    host.layout()
    let baselineLayers = recursiveLayerCount(in: host.controller.view.layer)
    let jumpLabel = L10n.Contacts.Contacts.Trace.jumpLabel
    #expect(!accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == jumpLabel })

    model.isVisible = true
    try await waitUntil(timeout: .seconds(3), "jump button should mount when visible") {
      host.window.layoutIfNeeded()
      return accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == jumpLabel }
        && recursiveLayerCount(in: host.controller.view.layer) > baselineLayers
    }

    model.isVisible = false
    try await waitUntil(timeout: .seconds(3), "jump button should unmount when hidden") {
      host.window.layoutIfNeeded()
      return !accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == jumpLabel }
        && recursiveLayerCount(in: host.controller.view.layer) <= baselineLayers
    }
  }

  private func recursiveLayerCount(in layer: CALayer) -> Int {
    1 + (layer.sublayers ?? []).reduce(0) { $0 + recursiveLayerCount(in: $1) }
  }
}
