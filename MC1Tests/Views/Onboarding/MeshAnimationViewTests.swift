@testable import MC1
import SwiftUI
import Testing
import UIKit

@Observable
@MainActor
private final class MeshAnimationHostModel {
  var scenePhase: ScenePhase = .active
}

@Suite("MeshAnimationView", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MeshAnimationViewTests {
  private enum Layout {
    static let viewport = CGRect(x: 0, y: 0, width: 240, height: 200)
    static let viewWidth: CGFloat = 200
    static let settleDelay = Duration.milliseconds(100)
    static let sampleGap = Duration.milliseconds(150)
  }

  private struct HostView: View {
    let model: MeshAnimationHostModel

    var body: some View {
      MeshAnimationView()
        .frame(width: Layout.viewWidth)
        .background(Color(.systemBackground))
        .environment(\.scenePhase, model.scenePhase)
    }
  }

  @Test
  func `animates while active and pauses when inactive`() async throws {
    let model = MeshAnimationHostModel()
    let host = try HostedWindow(frame: Layout.viewport, root: HostView(model: model))
    defer { host.close() }

    try await Task.sleep(for: Layout.settleDelay)
    host.layout()
    if !UIAccessibility.isReduceMotionEnabled {
      #expect(try await framesDiffer(in: host.controller.view))
    }

    model.scenePhase = .inactive
    try await Task.sleep(for: Layout.settleDelay)
    host.layout()
    #expect(try await !framesDiffer(in: host.controller.view))
  }

  private func framesDiffer(in view: UIView) async throws -> Bool {
    let first = snapshotPNG(of: view)
    try await Task.sleep(for: Layout.sampleGap)
    let second = snapshotPNG(of: view)
    return first != second
  }

  private func snapshotPNG(of view: UIView) -> Data? {
    let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
    let image = renderer.image { _ in
      view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
    }
    return image.pngData()
  }
}
