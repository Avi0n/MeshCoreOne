@testable import MC1
import SwiftUI
import Testing
import UIKit

@Observable
@MainActor
private final class EdgeEffectHarnessModel {
  var rows: [ChatBottomChromeEdgeEffectTests.Row]
  var isLoaded: Bool
  var generation = 0
  var isAtBottom = true
  var unreadCount = 0

  init(rows: [ChatBottomChromeEdgeEffectTests.Row], isLoaded: Bool = true) {
    self.rows = rows
    self.isLoaded = isLoaded
  }
}

@Suite("Chat bottom chrome edge effect", .serialized)
@MainActor
struct ChatBottomChromeEdgeEffectTests {
  struct Row: Identifiable, Hashable {
    let id: UUID
    let index: Int
  }

  private enum Metrics {
    static let windowFrame = CGRect(x: 0, y: 0, width: 390, height: 600)
    static let rowCount = 40
    static let rowHeight: CGFloat = 44
    static let chromeHeight: CGFloat = 52
    static let waitTimeout: TimeInterval = 5
    static let runLoopSlice: TimeInterval = 0.02
  }

  private struct RowCell: View {
    let item: Row
    var body: some View {
      Color.blue.frame(height: Metrics.rowHeight)
    }
  }

  /// Observes `model.isLoaded` and `model.generation` inside the timeline subtree
  /// so the outer view applying `.chatBottomChrome` does not re-evaluate on changes.
  private struct TimelineBody: View {
    @Bindable var model: EdgeEffectHarnessModel

    var body: some View {
      if model.isLoaded {
        ChatTiledView(
          items: model.rows,
          cellContent: { RowCell(item: $0) },
          isAtBottom: $model.isAtBottom,
          unreadCount: $model.unreadCount
        )
        .id(model.generation)
      } else {
        Color.clear
      }
    }
  }

  private struct OuterHarness: View {
    let model: EdgeEffectHarnessModel

    var body: some View {
      TimelineBody(model: model)
        .chatBottomChrome(canvas: Color(.systemBackground)) {
          Color.clear.frame(height: Metrics.chromeHeight)
        }
        .environment(\.scenePhase, .active)
    }
  }

  private final class AppearanceControlledContainer: UIViewController {
    override var shouldAutomaticallyForwardAppearanceMethods: Bool {
      false
    }
  }

  @MainActor
  private final class AppearanceHarnessWindow {
    let window: UIWindow
    let container: AppearanceControlledContainer
    let child: UIViewController
    private let previousKeyWindow: UIWindow?

    init(root: some View) throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      previousKeyWindow = scene.keyWindow
      container = AppearanceControlledContainer()
      child = UIHostingController(rootView: root)
      window = UIWindow(windowScene: scene)
      window.frame = Metrics.windowFrame
      window.rootViewController = container
      window.makeKeyAndVisible()

      container.addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      container.view.addSubview(child.view)
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: container.view.topAnchor),
        child.view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
        child.view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
        child.view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
      ])
      child.didMove(toParent: container)
      window.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: Metrics.runLoopSlice))
    }

    func close() {
      window.isHidden = true
      window.rootViewController = nil
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }
  }

  private func makeRows(count: Int = Metrics.rowCount) -> [Row] {
    (0..<count).map { Row(id: UUID(), index: $0) }
  }

  private func findCollectionView(in view: UIView) -> UICollectionView? {
    if let collectionView = view as? UICollectionView { return collectionView }
    for subview in view.subviews {
      if let found = findCollectionView(in: subview) { return found }
    }
    return nil
  }

  @available(iOS 26.0, *)
  private func edgeInteractions(in view: UIView) -> [(view: UIView, interaction: UIScrollEdgeElementContainerInteraction)] {
    var result: [(UIView, UIScrollEdgeElementContainerInteraction)] = []
    for interaction in view.interactions {
      if let edgeInteraction = interaction as? UIScrollEdgeElementContainerInteraction {
        result.append((view, edgeInteraction))
      }
    }
    for subview in view.subviews {
      result.append(contentsOf: edgeInteractions(in: subview))
    }
    return result
  }

  private func waitForCondition(
    in window: UIWindow,
    timeout: TimeInterval = Metrics.waitTimeout,
    predicate: () -> Bool
  ) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline {
      window.layoutIfNeeded()
      if predicate() { return true }
      RunLoop.main.run(until: Date(timeIntervalSinceNow: Metrics.runLoopSlice))
    }
    return false
  }

  @Test
  func `binds bottom scroll-edge interaction before viewDidAppear`() throws {
    guard #available(iOS 26.0, *) else { return }
    let model = EdgeEffectHarnessModel(rows: makeRows())
    let harness = try AppearanceHarnessWindow(root: OuterHarness(model: model))
    defer { harness.close() }

    let hasCollection = waitForCondition(in: harness.window) {
      findCollectionView(in: harness.window) != nil
    }
    try #require(hasCollection)

    let initialInteractions = edgeInteractions(in: harness.window)
    try #require(initialInteractions.count == 1)
    #expect(initialInteractions[0].interaction.scrollView == nil)

    harness.child.beginAppearanceTransition(true, animated: true)

    let bound = waitForCondition(in: harness.window) {
      guard let collectionView = findCollectionView(in: harness.window) else { return false }
      let interactions = edgeInteractions(in: harness.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === collectionView
    }
    #expect(bound)

    let interactions = edgeInteractions(in: harness.window)
    try #require(interactions.count == 1)
    let collectionView = try #require(findCollectionView(in: harness.window))
    #expect(interactions[0].interaction.edge == .bottom)
    #expect(interactions[0].interaction.scrollView === collectionView)
  }

  @Test
  func `rebinds automatically when ChatTiledView mounts asynchronously without parent update`() throws {
    guard #available(iOS 26.0, *) else { return }
    let model = EdgeEffectHarnessModel(rows: makeRows(), isLoaded: false)
    let host = try HostedWindow(frame: Metrics.windowFrame, root: OuterHarness(model: model))
    defer { host.close() }
    host.layout()

    let installedUnbound = waitForCondition(in: host.window) {
      let interactions = edgeInteractions(in: host.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView == nil
    }
    try #require(installedUnbound)

    model.isLoaded = true

    let rebound = waitForCondition(in: host.window) {
      guard let collectionView = findCollectionView(in: host.window) else { return false }
      let interactions = edgeInteractions(in: host.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === collectionView
    }
    #expect(rebound)
  }

  @Test
  func `rebinds to replacement collection view without duplicating interaction`() throws {
    guard #available(iOS 26.0, *) else { return }
    let model = EdgeEffectHarnessModel(rows: makeRows())
    let host = try HostedWindow(frame: Metrics.windowFrame, root: OuterHarness(model: model))
    defer { host.close() }
    host.layout()

    let initialReady = waitForCondition(in: host.window) {
      guard let collectionView = findCollectionView(in: host.window) else { return false }
      let interactions = edgeInteractions(in: host.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === collectionView
    }
    try #require(initialReady)

    let initialInteraction = try #require(edgeInteractions(in: host.window).first?.interaction)
    let initialCollectionView = try #require(findCollectionView(in: host.window))

    model.generation += 1

    let reboundToReplacement = waitForCondition(in: host.window) {
      guard let currentCollectionView = findCollectionView(in: host.window),
            currentCollectionView !== initialCollectionView else { return false }
      let interactions = edgeInteractions(in: host.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === currentCollectionView
    }
    #expect(reboundToReplacement)

    let finalInteractions = edgeInteractions(in: host.window)
    try #require(finalInteractions.count == 1)
    let finalCollectionView = try #require(findCollectionView(in: host.window))
    #expect(finalInteractions[0].interaction === initialInteraction)
    #expect(finalCollectionView !== initialCollectionView)
    #expect(finalInteractions[0].interaction.scrollView === finalCollectionView)
  }

  @Test
  func `clears on disappear and rebinds on viewWillAppear without waiting for viewDidAppear`() throws {
    guard #available(iOS 26.0, *) else { return }
    let model = EdgeEffectHarnessModel(rows: makeRows())
    let harness = try AppearanceHarnessWindow(root: OuterHarness(model: model))
    defer { harness.close() }

    harness.child.beginAppearanceTransition(true, animated: false)
    harness.child.endAppearanceTransition()

    let initiallyBound = waitForCondition(in: harness.window) {
      guard let collectionView = findCollectionView(in: harness.window) else { return false }
      let interactions = edgeInteractions(in: harness.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === collectionView
    }
    try #require(initiallyBound)

    let initialInteraction = try #require(edgeInteractions(in: harness.window).first?.interaction)

    harness.child.beginAppearanceTransition(false, animated: false)
    harness.child.endAppearanceTransition()

    let clearedOnDisappear = waitForCondition(in: harness.window) {
      let interactions = edgeInteractions(in: harness.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView == nil
    }
    #expect(clearedOnDisappear)
    #expect(edgeInteractions(in: harness.window).first?.interaction === initialInteraction)

    harness.child.beginAppearanceTransition(true, animated: true)

    let reboundBeforeDidAppear = waitForCondition(in: harness.window) {
      guard let collectionView = findCollectionView(in: harness.window) else { return false }
      let interactions = edgeInteractions(in: harness.window)
      return interactions.count == 1 && interactions[0].interaction.scrollView === collectionView
    }
    #expect(reboundBeforeDidAppear)
    #expect(edgeInteractions(in: harness.window).first?.interaction === initialInteraction)
  }
}
