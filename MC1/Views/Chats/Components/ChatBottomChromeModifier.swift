import SwiftUI
import UIKit

extension View {
  func chatBottomChrome(
    canvas: Color,
    @ViewBuilder content: () -> some View
  ) -> some View {
    modifier(ChatBottomChromeModifier(canvas: canvas, chrome: content()))
  }
}

private struct ChatBottomChromeModifier<Chrome: View>: ViewModifier {
  @Environment(\.scenePhase) private var scenePhase
  @State private var lift: CGFloat = 0
  @State private var homeInset: CGFloat = 0
  let canvas: Color
  let chrome: Chrome

  func body(content: Content) -> some View {
    Host(
      timeline: content, canvas: canvas, chrome: chrome,
      isActive: scenePhase == .active,
      onLiftChange: { next in
        guard next != lift else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { lift = next }
      },
      onHomeInsetChange: { next in
        guard next != homeInset else { return }
        homeInset = next
      }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea([.container, .keyboard], edges: .vertical)
    .environment(\.chatKeyboardLift, scenePhase == .active ? lift : 0)
    .environment(\.chatWindowHomeInset, homeInset)
  }

  private struct Host<Timeline: View>: UIViewControllerRepresentable {
    struct TimelineRoot: View {
      let timeline: Timeline
      var chromeHeight: CGFloat
      var topInset: CGFloat
      let environment: EnvironmentValues

      var body: some View {
        timeline
          .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: topInset).allowsHitTesting(false).accessibilityHidden(true)
          }
          .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: chromeHeight).allowsHitTesting(false).accessibilityHidden(true)
          }
          .environment(\.chatKeyboardLift, 0)
          .environment(\.self, environment)
      }
    }

    struct Root: View {
      let canvas: Color
      let chrome: Chrome
      var homeInset: CGFloat
      let environment: EnvironmentValues

      var body: some View {
        ChatBottomChrome(canvas: canvas, homeInset: homeInset) {
          chrome
        }
        .environment(\.chatKeyboardLift, 0)
        .environment(\.self, environment)
      }
    }

    let timeline: Timeline
    let canvas: Color
    let chrome: Chrome
    let isActive: Bool
    let onLiftChange: @MainActor (CGFloat) -> Void
    let onHomeInsetChange: @MainActor (CGFloat) -> Void

    func makeUIViewController(context: Context) -> Controller {
      Controller(
        timeline: TimelineRoot(timeline: timeline, chromeHeight: 0, topInset: 0, environment: context.environment),
        root: Root(canvas: canvas, chrome: chrome, homeInset: 0, environment: context.environment)
      )
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
      controller.onLiftChange = onLiftChange
      controller.onHomeInsetChange = onHomeInsetChange
      controller.isCompact = context.environment.horizontalSizeClass == .compact
      controller.isSceneActive = isActive
      withTransaction(context.transaction) {
        controller.timelineHost.rootView = TimelineRoot(
          timeline: timeline, chromeHeight: controller.chromeHeight, topInset: controller.topInset, environment: context.environment
        )
        controller.hosted.rootView = Root(
          canvas: canvas, chrome: chrome, homeInset: controller.homeInset, environment: context.environment
        )
      }
      controller.refreshActivity()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: Void) {
      controller.deactivate()
    }

    final class Controller: UIViewController {
      final class TimelineHostingController: UIHostingController<TimelineRoot> {
        var onLayout: (@MainActor () -> Void)?

        override func viewDidLayoutSubviews() {
          super.viewDidLayoutSubviews()
          onLayout?()
        }
      }

      let timelineHost: TimelineHostingController
      let hosted: UIHostingController<Root>
      var onLiftChange: @MainActor (CGFloat) -> Void = { _ in }
      var onHomeInsetChange: @MainActor (CGFloat) -> Void = { _ in }
      var isCompact = false
      var isSceneActive = false

      private let observer = ChatKeyboardLayoutObserver()
      private var keyboardLimit: NSLayoutConstraint?
      private var restingLimit: NSLayoutConstraint!
      private var restingPreference: NSLayoutConstraint!
      private var frozenBottom: NSLayoutConstraint?
      private var popGestures: [UIGestureRecognizer] = []
      private(set) var chromeHeight: CGFloat = 0
      private(set) var topInset: CGFloat = 0
      /// Home-indicator height requested from the window and written into the chrome.
      private(set) var homeInset: CGFloat = 0
      /// Spacer height already laid out in the chrome.
      /// The keyboard offset follows it so the pill stays above the keyboard while that spacer is still short.
      private var appliedHomeInset: CGFloat = 0
      private var lift: CGFloat = 0
      private var hasQueuedLiftReport = false
      private var hasQueuedHomeInsetReport = false
      private var isAppearingOrVisible = false
      private var isVisible = false
      private weak var boundEdgeScrollView: UIScrollView?
      private var bottomEdgeInteraction: (any UIInteraction)?

      init(timeline: TimelineRoot, root: Root) {
        timelineHost = TimelineHostingController(rootView: timeline)
        hosted = UIHostingController(rootView: root)
        super.init(nibName: nil, bundle: nil)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) {
        nil
      }

      deinit {
        NotificationCenter.default.removeObserver(self)
      }

      override func loadView() {
        view = PassThroughView()
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        observer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(observer)
        NSLayoutConstraint.activate([
          observer.topAnchor.constraint(equalTo: view.topAnchor),
          observer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
          observer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          observer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        observer.isInteractivePopActive = { [weak self] in self?.isPopActive == true }
        observer.onKeyboardFrameChange = { [weak self] in self?.updateKeyboardLimit() }
        observer.onLiftChange = { [weak self] value in
          guard let self else { return }
          lift = value
          queueLiftReport()
        }

        addChild(timelineHost)
        timelineHost.safeAreaRegions = []
        timelineHost.view.backgroundColor = .clear
        timelineHost.view.clipsToBounds = true
        timelineHost.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(timelineHost.view)
        timelineHost.didMove(toParent: self)
        timelineHost.onLayout = { [weak self] in
          self?.updateBottomEdgeEffectBinding()
        }

        addChild(hosted)
        hosted.safeAreaRegions = []
        hosted.sizingOptions = [.intrinsicContentSize]
        hosted.view.backgroundColor = .clear
        hosted.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosted.view)
        hosted.didMove(toParent: self)
        if #available(iOS 26.0, *) {
          let interaction = UIScrollEdgeElementContainerInteraction()
          interaction.edge = .bottom
          hosted.view.addInteraction(interaction)
          bottomEdgeInteraction = interaction
        }
        keyboardLimit = hosted.view.bottomAnchor.constraint(lessThanOrEqualTo: view.topAnchor)
        restingLimit = hosted.view.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
        restingPreference = hosted.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        restingPreference.priority = .defaultHigh
        NSLayoutConstraint.activate([
          timelineHost.view.topAnchor.constraint(equalTo: view.topAnchor),
          timelineHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          timelineHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          timelineHost.view.bottomAnchor.constraint(equalTo: hosted.view.bottomAnchor),
          hosted.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          hosted.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          restingLimit, restingPreference,
        ])
        observer.onWindowAttachment = { [weak self] in self?.refreshActivity() }
        for name in [
          UIResponder.keyboardWillHideNotification, UIResponder.keyboardWillShowNotification,
          UIResponder.keyboardDidShowNotification,
        ] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)), name: name, object: nil
          )
        }
      }

      override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isAppearingOrVisible = true
        updateBottomEdgeEffectBinding()
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isAppearingOrVisible = true
        isVisible = true
        popGestures = [navigationController?.interactivePopGestureRecognizer].compactMap(\.self)
        if #available(iOS 26, *), let gesture = navigationController?.interactiveContentPopGestureRecognizer {
          popGestures.append(gesture)
        }
        for gesture in popGestures {
          gesture.addTarget(self, action: #selector(popChanged))
        }
        refreshActivity()
      }

      override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        deactivate()
      }

      override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncHomeInset()
        let restingInset = restingBottomInset
        updateKeyboardLimit()
        restingLimit.constant = -restingInset
        restingPreference.constant = -restingInset
        updateBottomEdgeEffectBinding()
        let height = hosted.view.bounds.height
        let nextTopInset = view.safeAreaInsets.top
        guard height != chromeHeight || nextTopInset != topInset else { return }
        chromeHeight = height
        topInset = nextTopInset
        var timeline = timelineHost.rootView
        timeline.chromeHeight = height
        timeline.topInset = nextTopInset
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { timelineHost.rootView = timeline }
        timelineHost.view.layoutIfNeeded()
      }

      func refreshActivity() {
        guard isViewLoaded else { return }
        let active = isSceneActive && isVisible && view.window != nil
        let guide: UIKeyboardLayoutGuide? = if let window = view.window, let rootView = window.rootViewController?.view,
                                               rootView.window === window {
          rootView.keyboardLayoutGuide
        } else {
          nil
        }
        observer.setActive(active)
        observer.trackKeyboardLayoutGuide(active ? guide : nil)
        updateKeyboardLimit()
        keyboardLimit?.isActive = active && frozenBottom == nil
        if !active {
          frozenBottom?.isActive = false
          frozenBottom = nil
          hosted.view.endEditing(true)
          lift = 0
          queueLiftReport()
        }
        updateBottomEdgeEffectBinding()
      }

      private func updateKeyboardLimit() {
        guard isSceneActive, isVisible, !isPopActive, frozenBottom == nil,
              let window = view.window, let frame = observer.keyboardFrameInWindow else { return }
        let bottom = view.convert(frame, from: window).minY + keyboardHomeInset
        guard keyboardLimit?.constant != bottom else { return }
        keyboardLimit?.constant = bottom
        view.layoutIfNeeded()
      }

      private var keyboardHomeInset: CGFloat {
        appliedHomeInset
      }

      /// Home-indicator inset from the window. The view inset can include the tab bar while it hides.
      private func windowHomeInset() -> CGFloat {
        guard isCompact, let window = view.window else { return 0 }
        return window.safeAreaInsets.bottom
      }

      /// Uses the window's bottom safe area while the split is full-screen or overlaid so
      /// showing the tab bar over a dimmed chat does not shift the composer or timeline.
      private var restingBottomInset: CGFloat {
        if isCompact { return 0 }
        if let split = splitViewController, !split.isCollapsed,
           split.displayMode == .oneOverSecondary || split.displayMode == .secondaryOnly,
           let window = view.window {
          return window.safeAreaInsets.bottom
        }
        return view.safeAreaInsets.bottom
      }

      private func syncHomeInset() {
        let live = windowHomeInset()
        if live != homeInset {
          homeInset = live
          var root = hosted.rootView
          root.homeInset = live
          var transaction = Transaction(animation: nil)
          transaction.disablesAnimations = true
          withTransaction(transaction) { hosted.rootView = root }
          reportHomeInset()
        }
        let hosts = bottomInsetHosts(in: hosted.view)
        appliedHomeInset = hosts.map(\.reservedHeight).max() ?? 0
      }

      private func reportHomeInset() {
        guard !hasQueuedHomeInsetReport else { return }
        hasQueuedHomeInsetReport = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          hasQueuedHomeInsetReport = false
          onHomeInsetChange(homeInset)
        }
      }

      private func bottomInsetHosts(in root: UIView) -> [ChatWindowBottomInsetHost] {
        var found: [ChatWindowBottomInsetHost] = []
        if let host = root as? ChatWindowBottomInsetHost {
          found.append(host)
        }
        for child in root.subviews {
          found.append(contentsOf: bottomInsetHosts(in: child))
        }
        return found
      }

      func deactivate() {
        isAppearingOrVisible = false
        isVisible = false
        refreshActivity()
        for gesture in popGestures {
          gesture.removeTarget(self, action: #selector(popChanged))
        }
        popGestures.removeAll()
        frozenBottom?.isActive = false
        frozenBottom = nil
      }

      /// Binds UIKit's bottom `.soft` scroll-edge blur pocket to `hosted.view` so the
      /// progressive blur spans the entire find/input chrome (field, buttons, captions).
      func updateBottomEdgeEffectBinding() {
        guard #available(iOS 26.0, *), isViewLoaded,
              let interaction = bottomEdgeInteraction as? UIScrollEdgeElementContainerInteraction else { return }
        guard isAppearingOrVisible, let window = view.window else {
          clearBottomEdgeEffectBinding(interaction)
          return
        }
        if let bound = boundEdgeScrollView,
           bound.window === window,
           bound.isDescendant(of: timelineHost.view),
           interaction.scrollView === bound {
          return
        }
        guard let scrollView = findTimelineCollectionView(in: timelineHost.view),
              scrollView.window === window else {
          clearBottomEdgeEffectBinding(interaction)
          return
        }
        UIView.performWithoutAnimation {
          interaction.scrollView = scrollView
          boundEdgeScrollView = scrollView
          hosted.view.setNeedsLayout()
          scrollView.setNeedsLayout()
        }
      }

      @available(iOS 26.0, *)
      private func clearBottomEdgeEffectBinding(_ interaction: UIScrollEdgeElementContainerInteraction) {
        guard interaction.scrollView != nil || boundEdgeScrollView != nil else { return }
        interaction.scrollView = nil
        boundEdgeScrollView = nil
      }

      private func findTimelineCollectionView(in root: UIView) -> UICollectionView? {
        if let collectionView = root as? UICollectionView {
          return collectionView
        }
        for subview in root.subviews {
          if let found = findTimelineCollectionView(in: subview) {
            return found
          }
        }
        return nil
      }

      private var isPopActive: Bool {
        popTransitionCoordinator != nil
          || popGestures.contains { $0.state == .began || $0.state == .changed }
      }

      private var popTransitionCoordinator: (any UIViewControllerTransitionCoordinator)? {
        guard let coordinator = navigationController?.transitionCoordinator,
              coordinator.initiallyInteractive, coordinator.presentationStyle == .none else { return nil }
        return coordinator
      }

      @objc private func keyboardWillChange(_ notification: Notification) {
        synchronizePopFreeze()
      }

      @objc private func popChanged() {
        synchronizePopFreeze()
      }

      private func synchronizePopFreeze() {
        guard isSceneActive, isVisible, view.window != nil else { return }
        if isPopActive, frozenBottom == nil {
          let bottom = hosted.view.layer.presentation()?.frame.maxY ?? hosted.view.frame.maxY
          keyboardLimit?.isActive = false
          let constraint = hosted.view.bottomAnchor.constraint(equalTo: view.topAnchor, constant: bottom)
          constraint.isActive = true
          frozenBottom = constraint
        }
        if let coordinator = popTransitionCoordinator {
          coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.releasePopFreeze() }
        } else if !isPopActive {
          releasePopFreeze()
        }
      }

      private func releasePopFreeze() {
        frozenBottom?.isActive = false
        frozenBottom = nil
        refreshActivity()
      }

      private func queueLiftReport() {
        guard !hasQueuedLiftReport else { return }
        hasQueuedLiftReport = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          hasQueuedLiftReport = false
          onLiftChange(lift)
        }
      }

      private final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
          let hit = super.hitTest(point, with: event)
          return hit === self ? nil : hit
        }
      }
    }
  }
}
