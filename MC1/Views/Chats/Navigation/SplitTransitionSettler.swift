import SwiftUI
import UIKit

/// Defers column-visibility updates past interactive split gestures and
/// UIKit's settle spring, publishing only settled `UISplitViewController` state.
struct SplitTransitionSettler: UIViewControllerRepresentable {
  static let defaultPostGestureSettleDelay: Duration = .milliseconds(350)

  let columnVisibility: NavigationSplitViewVisibility
  let onSettledVisibilityChange: @MainActor (NavigationSplitViewVisibility) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onSettledVisibilityChange: onSettledVisibilityChange)
  }

  func makeUIViewController(context: Context) -> HostController {
    let host = HostController()
    let coordinator = context.coordinator
    host.onAttachAndReconcile = { [weak coordinator] controller in
      guard let coordinator, let split = Self.findSplitViewController(from: controller) else { return }
      coordinator.attach(to: split)
      coordinator.reconcile()
    }
    return host
  }

  func updateUIViewController(_ uiViewController: HostController, context: Context) {
    context.coordinator.onSettledVisibilityChange = onSettledVisibilityChange
    if let split = uiViewController.splitViewController {
      context.coordinator.attach(to: split)
    }
    context.coordinator.handleColumnVisibilityUpdate(columnVisibility)
  }

  static func dismantleUIViewController(_ uiViewController: HostController, coordinator: Coordinator) {
    uiViewController.onAttachAndReconcile = nil
    coordinator.tearDown()
  }

  @MainActor
  static func findSplitViewController(from host: UIViewController) -> UISplitViewController? {
    if let split = host.splitViewController {
      return split
    }
    var ancestor = host.parent
    while let current = ancestor {
      if let split = current as? UISplitViewController {
        return split
      }
      ancestor = current.parent
    }
    return nil
  }

  @MainActor
  final class Coordinator: NSObject {
    private static let maxGestureScanDepth = 1

    let postGestureSettleDelay: Duration
    var onSettledVisibilityChange: @MainActor (NavigationSplitViewVisibility) -> Void

    private weak var observedSplit: UISplitViewController?
    private var latestColumnVisibility: NavigationSplitViewVisibility
    private var lastHandledColumnVisibility: NavigationSplitViewVisibility?
    private var lastPublishedVisibility: NavigationSplitViewVisibility?
    private var observedTransitionCoordinatorID: ObjectIdentifier?
    private var trackedGestures = NSHashTable<UIGestureRecognizer>.weakObjects()
    private var activeGestureIDs: Set<ObjectIdentifier> = []
    private var postGestureSettleTask: Task<Void, Never>?
    private var nonInteractiveSyncTask: Task<Void, Never>?

    private var hasActiveSplitGesture: Bool {
      trackedGestures.allObjects.contains { $0.state == .began || $0.state == .changed }
    }

    init(
      postGestureSettleDelay: Duration = SplitTransitionSettler.defaultPostGestureSettleDelay,
      onSettledVisibilityChange: @escaping @MainActor (NavigationSplitViewVisibility) -> Void = { _ in }
    ) {
      self.postGestureSettleDelay = postGestureSettleDelay
      self.onSettledVisibilityChange = onSettledVisibilityChange
      self.latestColumnVisibility = .all
      super.init()
    }

    func attach(to split: UISplitViewController) {
      observedSplit = split
      scanGestures(in: split.view, depth: 0)
    }

    @objc func handleGesture(_ gesture: UIGestureRecognizer) {
      let gestureID = ObjectIdentifier(gesture)
      switch gesture.state {
      case .began, .changed:
        activeGestureIDs.insert(gestureID)
        cancelPendingTasks()
      case .ended, .cancelled, .failed:
        let wasActive = activeGestureIDs.remove(gestureID) != nil
        guard wasActive || gesture.state != .failed else { return }
        guard !hasActiveSplitGesture else { return }
        cancelPendingTasks()
        postGestureSettleTask = Task { @MainActor [weak self] in
          guard let self else { return }
          try? await Task.sleep(for: self.postGestureSettleDelay)
          guard !Task.isCancelled else { return }
          self.postGestureSettleTask = nil
          self.reconcile()
        }
      default:
        break
      }
    }

    func handleColumnVisibilityUpdate(_ columnVisibility: NavigationSplitViewVisibility) {
      latestColumnVisibility = columnVisibility
      guard columnVisibility != lastHandledColumnVisibility else { return }
      lastHandledColumnVisibility = columnVisibility
      guard let split = observedSplit else { return }
      if hasActiveSplitGesture || postGestureSettleTask != nil {
        return
      }
      if split.transitionCoordinator != nil {
        reconcile()
      } else {
        nonInteractiveSyncTask?.cancel()
        nonInteractiveSyncTask = Task { @MainActor [weak self] in
          guard let self, !Task.isCancelled else { return }
          self.nonInteractiveSyncTask = nil
          guard let split = self.observedSplit else { return }
          guard !self.hasActiveSplitGesture, self.postGestureSettleTask == nil else { return }
          if split.transitionCoordinator != nil {
            self.reconcile()
          } else {
            self.publish(self.latestColumnVisibility)
          }
        }
      }
    }

    func reconcile() {
      guard let split = observedSplit else { return }
      guard !hasActiveSplitGesture, postGestureSettleTask == nil else { return }
      if let transitionCoordinator = split.transitionCoordinator {
        let coordinatorID = ObjectIdentifier(transitionCoordinator as AnyObject)
        guard observedTransitionCoordinatorID != coordinatorID else { return }
        observedTransitionCoordinatorID = coordinatorID
        transitionCoordinator.animate(alongsideTransition: nil) { [weak self] _ in
          Task { @MainActor in
            self?.clearObservedTransitionCoordinator(transitionCoordinator)
            self?.reconcile()
          }
        }
      } else {
        let target: NavigationSplitViewVisibility = split.isCollapsed
          ? latestColumnVisibility
          : (split.displayMode == .secondaryOnly ? .detailOnly : .all)
        publish(target)
      }
    }

    func tearDown() {
      cancelPendingTasks()
      observedSplit = nil
      observedTransitionCoordinatorID = nil
      activeGestureIDs.removeAll()
      for gesture in trackedGestures.allObjects {
        gesture.removeTarget(self, action: #selector(handleGesture(_:)))
      }
      trackedGestures.removeAllObjects()
    }

    private func cancelPendingTasks() {
      postGestureSettleTask?.cancel()
      postGestureSettleTask = nil
      nonInteractiveSyncTask?.cancel()
      nonInteractiveSyncTask = nil
    }

    private func scanGestures(in view: UIView, depth: Int) {
      for gesture in view.gestureRecognizers ?? [] {
        trackGesture(gesture)
      }
      guard depth < Self.maxGestureScanDepth else { return }
      for subview in view.subviews {
        guard !(subview.next is UIViewController) else { continue }
        scanGestures(in: subview, depth: depth + 1)
      }
    }

    private func trackGesture(_ gesture: UIGestureRecognizer) {
      guard gesture is UIPanGestureRecognizer, !trackedGestures.contains(gesture) else { return }
      trackedGestures.add(gesture)
      gesture.addTarget(self, action: #selector(handleGesture(_:)))
    }

    private func clearObservedTransitionCoordinator(_ coordinator: UIViewControllerTransitionCoordinator) {
      guard observedTransitionCoordinatorID == ObjectIdentifier(coordinator as AnyObject) else { return }
      observedTransitionCoordinatorID = nil
    }

    private func publish(_ visibility: NavigationSplitViewVisibility) {
      guard visibility != lastPublishedVisibility else { return }
      lastPublishedVisibility = visibility
      onSettledVisibilityChange(visibility)
    }
  }

  final class HostController: UIViewController {
    var onAttachAndReconcile: (@MainActor (HostController) -> Void)?

    override func loadView() {
      let view = UIView()
      view.backgroundColor = .clear
      view.isUserInteractionEnabled = false
      self.view = view
    }

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      onAttachAndReconcile?(self)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      onAttachAndReconcile?(self)
    }
  }
}
