@testable import MC1
import MC1Services
import SwiftUI
import Testing
import UIKit

@Suite("InlineImageFragmentView", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct InlineImageFragmentViewTests {
  private enum Layout {
    static let viewport = CGRect(x: 0, y: 0, width: 390, height: 420)
    static let cardWidth: CGFloat = 280
    static let aspect: Double = 16.0 / 9.0
    static let heightTolerance: CGFloat = 1
    static let transitionSettle = Duration.milliseconds(400)
    static let shimmerSampleGap = Duration.milliseconds(150)
    static let pollStep = Duration.milliseconds(20)
    static let waitTimeout: TimeInterval = 3
  }

  @Observable
  @MainActor
  fileprivate final class HarnessModel {
    var inlineImage: InlineImage
    var resolvedImage: UIImage?
    var retryCount = 0

    init(inlineImage: InlineImage, resolvedImage: UIImage? = nil) {
      self.inlineImage = inlineImage
      self.resolvedImage = resolvedImage
    }
  }

  private struct HarnessView: View {
    let model: HarnessModel

    var body: some View {
      InlineImageFragmentView(
        inlineImage: model.inlineImage,
        isOutgoing: false,
        imageResolver: { _ in model.resolvedImage },
        onTap: {},
        onRetry: { model.retryCount += 1 }
      )
      .frame(width: Layout.cardWidth)
      .background(Color(.systemBackground))
      .environment(\.scenePhase, .active)
    }
  }

  @Test
  func `loaded image unmounts shimmer and preserves reserved card height`() async throws {
    let url = try #require(URL(string: "https://example.com/photo.png"))
    let ref = ImageReference(cacheKey: UUID(), role: .inline)
    let model = HarnessModel(
      inlineImage: InlineImage(state: .loading(url), autoPlayGIFs: false, cachedAspect: Layout.aspect)
    )
    let host = try mount(model)
    defer { host.tearDown() }

    try await Task.sleep(for: Layout.transitionSettle)
    host.window.layoutIfNeeded()
    let loadingHeight = host.controller.view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
    #expect(loadingHeight > 0)

    if !UIAccessibility.isReduceMotionEnabled {
      #expect(try await framesDiffer(in: host.controller.view))
    }

    model.resolvedImage = makeSolidImage()
    model.inlineImage = InlineImage(state: .loaded(ref, isGIF: false), autoPlayGIFs: false, cachedAspect: Layout.aspect)
    try await waitUntil {
      accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == L10n.Chats.Chats.InlineImage.imageAccessibility }
    }
    try await Task.sleep(for: Layout.transitionSettle)
    host.window.layoutIfNeeded()

    let loadedHeight = host.controller.view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
    #expect(abs(loadedHeight - loadingHeight) <= Layout.heightTolerance)
    #expect(try await !framesDiffer(in: host.controller.view))
  }

  @Test
  func `failed image unmounts shimmer behind retry layer and remounts on retry`() async throws {
    let url = try #require(URL(string: "https://example.com/broken.png"))
    let model = HarnessModel(
      inlineImage: InlineImage(state: .loading(url), autoPlayGIFs: false, cachedAspect: Layout.aspect)
    )
    let host = try mount(model)
    defer { host.tearDown() }

    model.inlineImage = InlineImage(state: .failed(url), autoPlayGIFs: false, cachedAspect: Layout.aspect)
    try await waitUntil {
      accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == L10n.Chats.Chats.InlineImage.failedLabel }
    }
    try await Task.sleep(for: Layout.transitionSettle)
    host.window.layoutIfNeeded()
    #expect(try await !framesDiffer(in: host.controller.view))

    let retryNode = try #require(
      accessibilityNodes(in: host.window).first { $0.accessibilityLabel == L10n.Chats.Chats.InlineImage.failedLabel }
    )
    #expect(retryNode.accessibilityActivate())
    #expect(model.retryCount == 1)

    model.inlineImage = InlineImage(state: .loading(url), autoPlayGIFs: false, cachedAspect: Layout.aspect)
    try await waitUntil {
      !accessibilityNodes(in: host.window).contains { $0.accessibilityLabel == L10n.Chats.Chats.InlineImage.failedLabel }
    }
    try await Task.sleep(for: Layout.transitionSettle)
    if !UIAccessibility.isReduceMotionEnabled {
      #expect(try await framesDiffer(in: host.controller.view))
    }
  }

  private struct WindowHost {
    let window: UIWindow
    let controller: UIHostingController<HarnessView>
    let previousKeyWindow: UIWindow?

    @MainActor
    func tearDown() {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }
  }

  private func mount(_ model: HarnessModel) throws -> WindowHost {
    let scene = try #require(
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
        ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let previousKeyWindow = scene.keyWindow
    let controller = UIHostingController(rootView: HarnessView(model: model))
    let window = UIWindow(windowScene: scene)
    window.frame = Layout.viewport
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
    return WindowHost(window: window, controller: controller, previousKeyWindow: previousKeyWindow)
  }

  private func makeSolidImage() -> UIImage {
    let size = CGSize(width: 16, height: 9)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
      UIColor.systemBlue.setFill()
      context.fill(CGRect(origin: .zero, size: size))
    }
  }

  private func framesDiffer(in view: UIView) async throws -> Bool {
    let first = snapshotPNG(of: view)
    try await Task.sleep(for: Layout.shimmerSampleGap)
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

  private func waitUntil(condition: @MainActor () -> Bool) async throws {
    let deadline = Date(timeIntervalSinceNow: Layout.waitTimeout)
    while Date() < deadline {
      if condition() { return }
      try await Task.sleep(for: Layout.pollStep)
    }
    #expect(condition())
  }

  private func accessibilityNodes(in root: NSObject) -> [NSObject] {
    var result: [NSObject] = []
    var stack: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while let node = stack.popLast() {
      guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
      result.append(node)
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
    return result
  }
}
