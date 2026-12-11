import CoreGraphics
@testable import MC1
import SwiftUI
import Testing
import UIKit

@Suite("ChatKeyboardLift", .serialized)
struct ChatKeyboardLiftTests {
  private let windowBounds = CGRect(x: 0, y: 0, width: 390, height: 852)
  private let homeIndicator: CGFloat = 34

  private enum HostedLayout {
    static let compactSize = CGSize(width: 390, height: 844)
    static let regularSize = CGSize(width: 1024, height: 768)
    static let composerHeight: CGFloat = 52
    static let startupTimeout: TimeInterval = 5
    static let runLoopSlice: TimeInterval = 0.02
    static let tolerance: CGFloat = 1
    static let keyboardTolerance: CGFloat = 8
    static let minimumKeyboardTravel: CGFloat = 100
  }

  private struct NativeChromeBoundsHost: View {
    var body: some View {
      NavigationStack {
        Color.clear
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .chatBottomChrome(canvas: Color(.systemBackground)) {
            Color.gray
              .frame(height: HostedLayout.composerHeight)
              .background { LiftBarMarker() }
          }
          .navigationTitle("Keyboard bounds")
          .navigationBarTitleDisplayMode(.inline)
      }
      .environment(\.scenePhase, .active)
    }
  }

  private struct RegularChromeHost: View {
    var body: some View {
      NavigationStack {
        Color.clear
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .chatBottomChrome(canvas: Color(.systemBackground)) {
            TextField("Message", text: .constant(""))
              .frame(height: HostedLayout.composerHeight)
              .background { LiftBarMarker() }
          }
          .navigationTitle("Regular chrome")
          .navigationBarTitleDisplayMode(.inline)
      }
      .environment(\.scenePhase, .active)
    }
  }

  @Test
  @MainActor
  func `native chat observer owns the window bottom at compact and regular widths`() async throws {
    for regularWidth in [false, true] {
      try await assertObserverOwnsWindowBottom(regularWidth: regularWidth)
    }
  }

  @MainActor
  private func assertObserverOwnsWindowBottom(regularWidth: Bool) async throws {
    var readyScene: UIWindowScene?
    let deadline = Date(timeIntervalSinceNow: HostedLayout.startupTimeout)
    repeat {
      readyScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
      if readyScene != nil { break }
      try await Task.sleep(for: .seconds(HostedLayout.runLoopSlice))
    } while Date() < deadline
    let scene = try #require(readyScene, "Timed out waiting for a foreground app scene with a key window")
    let previousKeyWindow = scene.keyWindow
    let size = regularWidth ? HostedLayout.regularSize : HostedLayout.compactSize
    let controller = UIHostingController(rootView: NativeChromeBoundsHost())
    controller.traitOverrides.horizontalSizeClass = regularWidth ? .regular : .compact
    controller.traitOverrides.verticalSizeClass = .regular
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    defer {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }
    window.layoutIfNeeded()
    let guide = controller.view.keyboardLayoutGuide
    let attachmentDeadline = Date(timeIntervalSinceNow: HostedLayout.startupTimeout)
    while controller.view.superview?.constraints.contains(where: {
      ($0.secondItem as? UIKeyboardLayoutGuide) === guide && $0.isActive && $0.firstAttribute == .bottom
        && $0.secondAttribute == .top && $0.relation == .equal
    }) != true, Date() < attachmentDeadline {
      try await Task.sleep(for: .seconds(HostedLayout.runLoopSlice))
      window.layoutIfNeeded()
    }

    if !regularWidth {
      try #require(window.safeAreaInsets.bottom > 0, "The compact fixture must include the home indicator")
    }
    let observer = try #require(findObserver(in: window))
    let container = try #require(controller.view.superview)
    let frame = observer.convert(observer.bounds, to: window)
    #expect(
      abs(frame.maxY - window.bounds.maxY) < HostedLayout.tolerance,
      "regular=\(regularWidth), observer=\(frame), window=\(window.bounds), safeArea=\(window.safeAreaInsets)"
    )
    let keyboardConstraints = container.constraints.filter {
      ($0.secondItem as? UIKeyboardLayoutGuide) === guide
    }
    let trackingLimit = try #require(keyboardConstraints.first {
      $0.isActive && $0.firstAttribute == .bottom && $0.secondAttribute == .top && $0.relation == .equal
    })
    let tracker = try #require(trackingLimit.firstItem as? UIView)
    #expect(tracker.superview === container)
  }

  @Test
  @MainActor
  func `composer clears the home indicator when the window inset arrives after attachment`() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive && $0.keyWindow != nil })
    let previousKeyWindow = scene.keyWindow
    let controller = UIHostingController(rootView: NativeChromeBoundsHost())
    controller.traitOverrides.horizontalSizeClass = .compact
    controller.traitOverrides.verticalSizeClass = .regular
    let window = AdjustableSafeAreaWindow(windowScene: scene)
    window.bottomInset = 0
    window.frame = CGRect(origin: .zero, size: HostedLayout.compactSize)
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    defer {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }

    let early = try await waitForBar(in: window)
    #expect(abs(window.bounds.maxY - early.maxY) <= HostedLayout.tolerance)
    window.bottomInset = homeIndicator
    let late = try await waitForBarGap(controller: controller, expected: homeIndicator)
    #expect(abs((window.bounds.maxY - late.maxY) - homeIndicator) <= HostedLayout.tolerance)
  }

  @Test
  @MainActor
  func `regular width keeps the timeline at the window bottom and the composer flush with the keyboard`() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive && $0.keyWindow != nil })
    let previousKeyWindow = scene.keyWindow
    let controller = UIHostingController(rootView: RegularChromeHost())
    controller.traitOverrides.horizontalSizeClass = .regular
    controller.traitOverrides.verticalSizeClass = .regular
    let window = AdjustableSafeAreaWindow(windowScene: scene)
    window.bottomInset = 0
    window.frame = CGRect(origin: .zero, size: HostedLayout.regularSize)
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    defer {
      window.endEditing(true)
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }

    let early = try await waitForBar(in: window)
    #expect(abs(window.bounds.maxY - early.maxY) <= HostedLayout.tolerance)
    let earlyTimeline = try #require(timelineMaxY(in: window), "timeline did not mount")
    #expect(abs(earlyTimeline - window.bounds.maxY) <= HostedLayout.tolerance)

    controller.additionalSafeAreaInsets.bottom = homeIndicator
    let late = try await waitForBarGap(controller: controller, expected: homeIndicator)
    #expect(
      abs((window.bounds.maxY - late.maxY) - homeIndicator) <= HostedLayout.tolerance,
      "bar=\(late) windowSafe=\(window.safeAreaInsets) viewSafe=\(controller.view.safeAreaInsets)"
    )
    let lateTimeline = try #require(timelineMaxY(in: window))
    #expect(
      abs(lateTimeline - window.bounds.maxY) <= HostedLayout.tolerance,
      "timeline=\(lateTimeline) window=\(window.bounds.maxY)"
    )
    let spacer = try #require(bottomInsetHost(in: window), "regular chrome did not reserve the home indicator")
    let spacerFrame = spacer.convert(spacer.bounds, to: nil)
    #expect(abs(spacer.reservedHeight - homeIndicator) <= HostedLayout.tolerance)
    #expect(abs(spacerFrame.maxY - window.bounds.maxY) <= HostedLayout.tolerance)

    let input = try #require(findTextInput(in: window), "composer field did not mount")
    let restingKeyboardTop = keyboardTop(controller: controller, window: window)
    disconnectHardwareKeyboard()
    #expect(input.becomeFirstResponder())
    let aligned = try await waitForComposerAlignedWithKeyboard(
      controller: controller,
      window: window,
      restingKeyboardTop: restingKeyboardTop
    )
    #expect(
      aligned.keyboardTop < restingKeyboardTop - HostedLayout.minimumKeyboardTravel,
      "keyboard stayed at \(aligned.keyboardTop); resting \(restingKeyboardTop)"
    )
    #expect(
      abs(aligned.composerMaxY - aligned.keyboardTop) <= HostedLayout.keyboardTolerance,
      "composer=\(aligned.composerMaxY) keyboard=\(aligned.keyboardTop) spacer=\(spacer.reservedHeight)"
    )
  }

  @MainActor
  private func waitForBar(in window: UIWindow) async throws -> CGRect {
    let deadline = Date(timeIntervalSinceNow: HostedLayout.startupTimeout)
    while Date() < deadline {
      window.layoutIfNeeded()
      if let bar = findBar(in: window), bar.height > 1 { return bar }
      try await Task.sleep(for: .seconds(HostedLayout.runLoopSlice))
    }
    return try #require(findBar(in: window), "Composer marker did not mount")
  }

  @MainActor
  private func waitForBarGap(controller: UIViewController, expected: CGFloat) async throws -> CGRect {
    let window = try #require(controller.view.window)
    let deadline = Date(timeIntervalSinceNow: HostedLayout.startupTimeout)
    var latest = CGRect.zero
    while Date() < deadline {
      // `AdjustableSafeAreaWindow`'s inset override does not mark the hierarchy dirty, so layout has to be requested explicitly.
      markNeedsLayout(controller.view)
      controller.view.layoutIfNeeded()
      if let bar = findBar(in: window), bar.height > 1 {
        latest = bar
        if abs((window.bounds.maxY - bar.maxY) - expected) <= HostedLayout.tolerance {
          return bar
        }
      }
      try await Task.sleep(for: .seconds(HostedLayout.runLoopSlice))
    }
    return latest
  }

  @MainActor
  private func markNeedsLayout(_ view: UIView) {
    view.setNeedsLayout()
    view.subviews.forEach(markNeedsLayout)
  }

  @MainActor
  private func findBar(in view: UIView) -> CGRect? {
    if view.accessibilityIdentifier == LiftBarMarker.identifier {
      return view.convert(view.bounds, to: nil)
    }
    for child in view.subviews {
      if let frame = findBar(in: child) { return frame }
    }
    return nil
  }

  @MainActor
  private func timelineMaxY(in window: UIWindow) -> CGFloat? {
    guard let marker = findMarkerView(in: window) else { return nil }
    var current: UIView? = marker
    while let view = current {
      if let parent = view.superview {
        let timeline = parent.subviews
          .filter { $0 !== view && !($0 is ChatKeyboardLayoutObserver) }
          .max { $0.bounds.height < $1.bounds.height }
        if let timeline, timeline.bounds.height > view.bounds.height + HostedLayout.composerHeight {
          return timeline.convert(timeline.bounds, to: nil).maxY
        }
      }
      current = view.superview
    }
    return nil
  }

  @MainActor
  private func findMarkerView(in view: UIView) -> UIView? {
    if view.accessibilityIdentifier == LiftBarMarker.identifier { return view }
    for child in view.subviews {
      if let found = findMarkerView(in: child) { return found }
    }
    return nil
  }

  @MainActor
  private func bottomInsetHost(in view: UIView) -> ChatWindowBottomInsetHost? {
    if let host = view as? ChatWindowBottomInsetHost { return host }
    for child in view.subviews {
      if let host = bottomInsetHost(in: child) { return host }
    }
    return nil
  }

  @MainActor
  private func findTextInput(in view: UIView) -> UIView? {
    if view is UITextField || view is UITextView { return view }
    for child in view.subviews {
      if let found = findTextInput(in: child) { return found }
    }
    return nil
  }

  @MainActor
  private func disconnectHardwareKeyboard() {
    let selector = NSSelectorFromString("setHardwareLayout:")
    for mode in UITextInputMode.activeInputModes where mode.responds(to: selector) {
      mode.perform(selector, with: nil)
    }
  }

  @MainActor
  private func keyboardTop(controller: UIViewController, window: UIWindow) -> CGFloat {
    let guide = controller.view.keyboardLayoutGuide
    return controller.view.convert(guide.layoutFrame, to: window).minY
  }

  @MainActor
  private func waitForComposerAlignedWithKeyboard(
    controller: UIViewController,
    window: UIWindow,
    restingKeyboardTop: CGFloat
  ) async throws -> (composerMaxY: CGFloat, keyboardTop: CGFloat) {
    let deadline = Date(timeIntervalSinceNow: HostedLayout.startupTimeout)
    var latestComposer = restingKeyboardTop
    var latestKeyboard = restingKeyboardTop
    while Date() < deadline {
      window.layoutIfNeeded()
      latestKeyboard = keyboardTop(controller: controller, window: window)
      latestComposer = findBar(in: window)?.maxY ?? latestComposer
      let keyboardShown = latestKeyboard < restingKeyboardTop - HostedLayout.minimumKeyboardTravel
      if keyboardShown, abs(latestComposer - latestKeyboard) <= HostedLayout.keyboardTolerance {
        return (latestComposer, latestKeyboard)
      }
      try await Task.sleep(for: .seconds(HostedLayout.runLoopSlice))
    }
    return (latestComposer, latestKeyboard)
  }

  @Test
  @MainActor
  func `observer rebinds the root guide after detachment and a window change`() throws {
    let controller = UIViewController()
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive && $0.keyWindow != nil })
    let previousKeyWindow = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: HostedLayout.compactSize)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
      previousKeyWindow?.makeKey()
    }
    let observer = ChatKeyboardLayoutObserver()
    observer.setActive(true)
    observer.onWindowAttachment = { [weak observer] in
      guard let observer else { return }
      observer.trackKeyboardLayoutGuide(observer.window?.rootViewController?.view.keyboardLayoutGuide)
    }
    controller.view.addSubview(observer)
    let guide = controller.view.keyboardLayoutGuide
    let container = try #require(controller.view.superview)
    let original = try #require(container.constraints.first {
      ($0.secondItem as? UIKeyboardLayoutGuide) === guide && $0.firstAttribute == .bottom
    })
    let tracker = try #require(original.firstItem as? UIView)
    let originalConstraints = container.constraints.filter { ($0.firstItem as? UIView) === tracker }
    #expect(tracker.superview === container)
    #expect(original.isActive)
    observer.removeFromSuperview()
    #expect(originalConstraints.allSatisfy { !$0.isActive })
    #expect(tracker.superview == nil)
    controller.view.addSubview(observer)
    let rebound = try #require(container.constraints.first {
      ($0.secondItem as? UIKeyboardLayoutGuide) === guide && $0.firstAttribute == .bottom
    })
    #expect(rebound.isActive)
    #expect(rebound !== original)
    let nextController = UIViewController()
    let nextWindow = try UIWindow(windowScene: #require(window.windowScene))
    nextWindow.frame = window.frame
    nextWindow.rootViewController = nextController
    nextWindow.makeKeyAndVisible()
    defer {
      nextWindow.rootViewController = nil
      nextWindow.isHidden = true
      nextWindow.windowScene = nil
    }
    nextController.view.addSubview(observer)
    let nextGuide = nextController.view.keyboardLayoutGuide
    let nextContainer = try #require(nextController.view.superview)
    #expect(!rebound.isActive)
    let nextLimit = try #require(nextContainer.constraints.first {
      $0.isActive && ($0.secondItem as? UIKeyboardLayoutGuide) === nextGuide && $0.firstAttribute == .bottom
    })
    let nextTracker = try #require(nextLimit.firstItem as? UIView)
    #expect(nextTracker.superview === nextContainer)
    observer.setActive(false)
    observer.trackKeyboardLayoutGuide(nil)
    #expect(!nextLimit.isActive)
    #expect(nextTracker.superview == nil)
    observer.setActive(true)
    observer.trackKeyboardLayoutGuide(nextGuide)
    let resumed = try #require(nextContainer.constraints.first {
      $0.isActive && ($0.secondItem as? UIKeyboardLayoutGuide) === nextGuide && $0.firstAttribute == .bottom
    })
    let resumedTracker = try #require(resumed.firstItem as? UIView)
    #expect(resumedTracker.superview === nextContainer)
    observer.trackKeyboardLayoutGuide(nil)
    #expect(resumedTracker.superview == nil)
    #expect(!nextContainer.constraints.contains {
      $0.isActive && ($0.firstItem as? UIView) === resumedTracker
    })
    observer.removeFromSuperview()
  }

  @MainActor
  private func findObserver(in view: UIView) -> ChatKeyboardLayoutObserver? {
    if let observer = view as? ChatKeyboardLayoutObserver { return observer }
    for child in view.subviews {
      if let observer = findObserver(in: child) { return observer }
    }
    return nil
  }

  @Test
  func `off-screen keyboard produces zero lift`() {
    let frame = CGRect(x: 0, y: 852, width: 390, height: 336)
    let lift = ChatKeyboardLift.ownedBottomPadding(
      keyboardFrameInWindow: frame,
      windowBounds: windowBounds,
      bottomSafeArea: homeIndicator
    )
    #expect(lift == 0)
  }

  @Test
  func `null intersection produces zero lift`() {
    let frame = CGRect(x: 0, y: 900, width: 390, height: 336)
    let lift = ChatKeyboardLift.ownedBottomPadding(
      keyboardFrameInWindow: frame,
      windowBounds: windowBounds,
      bottomSafeArea: homeIndicator
    )
    #expect(lift == 0)
  }

  @Test
  func `docked keyboard subtracts home indicator so the bar sits flush`() {
    // Keyboard covers the bottom 336pt of the window, including the home indicator.
    let frame = CGRect(x: 0, y: 852 - 336, width: 390, height: 336)
    let lift = ChatKeyboardLift.ownedBottomPadding(
      keyboardFrameInWindow: frame,
      windowBounds: windowBounds,
      bottomSafeArea: homeIndicator
    )
    #expect(lift == 336 - homeIndicator)
  }

  @Test
  func `zero home indicator uses full overlap`() {
    let frame = CGRect(x: 0, y: 852 - 300, width: 390, height: 300)
    let lift = ChatKeyboardLift.ownedBottomPadding(
      keyboardFrameInWindow: frame,
      windowBounds: windowBounds,
      bottomSafeArea: 0
    )
    #expect(lift == 300)
  }

  @Test
  func `partial overlap below home indicator clamps to zero`() {
    // Overlap shorter than the home indicator must not produce negative lift.
    let frame = CGRect(x: 0, y: 852 - 20, width: 390, height: 20)
    let lift = ChatKeyboardLift.ownedBottomPadding(
      keyboardFrameInWindow: frame,
      windowBounds: windowBounds,
      bottomSafeArea: homeIndicator
    )
    #expect(lift == 0)
  }

  @Test
  func `interactive pop keeps current lift on a drop`() {
    let resolved = ChatKeyboardLift.resolvedLift(
      current: 302,
      proposed: 0,
      isInteractivePopActive: true
    )
    #expect(resolved == 302)
  }

  @Test
  func `hide without interactive pop applies proposed lift`() {
    let resolved = ChatKeyboardLift.resolvedLift(
      current: 302,
      proposed: 0,
      isInteractivePopActive: false
    )
    #expect(resolved == 0)
  }

  @Test
  func `interactive pop still applies a higher lift`() {
    let resolved = ChatKeyboardLift.resolvedLift(
      current: 200,
      proposed: 302,
      isInteractivePopActive: true
    )
    #expect(resolved == 302)
  }

  @Test
  @MainActor
  func `re-tracking same guide and laying out does not re-wake sampling`() {
    let (window, owner, observer) = makeHiddenSamplingFixture()
    defer { observer.removeFromSuperview(); _ = window }

    #expect(observer.isSampling)
    for _ in 0..<3 {
      observer.sample(now: 100)
    }
    #expect(!observer.isSampling)

    observer.trackKeyboardLayoutGuide(owner.keyboardLayoutGuide)
    observer.layoutSubviews()
    #expect(!observer.isSampling)
  }

  @Test
  @MainActor
  func `detaching guide owner stops sampling on next sample`() {
    let (window, owner, observer) = makeHiddenSamplingFixture()
    defer { observer.removeFromSuperview(); _ = window }

    #expect(observer.isSampling)
    owner.removeFromSuperview()
    #expect(observer.keyboardFrameInWindow == nil)

    observer.sample(now: 100)
    #expect(!observer.isSampling)
  }

  @Test
  @MainActor
  func `nil presentation layers settle and stop after three samples`() throws {
    let (window, _, observer) = makeHiddenSamplingFixture()
    defer { observer.removeFromSuperview(); _ = window }

    try #require(window.layer.presentation() == nil)
    #expect(observer.isSampling)

    observer.sample(now: 100)
    #expect(observer.isSampling)
    observer.sample(now: 100)
    #expect(observer.isSampling)
    observer.sample(now: 100)
    #expect(!observer.isSampling)
  }

  @Test
  @MainActor
  func `active transition deadline holds sampling open across nil presentations`() throws {
    let (window, _, observer) = makeHiddenSamplingFixture()
    defer { observer.removeFromSuperview(); _ = window }

    try #require(window.layer.presentation() == nil)
    let start = CACurrentMediaTime()
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil,
      userInfo: [UIResponder.keyboardAnimationDurationUserInfoKey: 0.25]
    )

    for _ in 0..<4 {
      observer.sample(now: start)
      #expect(observer.isSampling)
    }

    observer.sample(now: start + 1.0)
    #expect(!observer.isSampling)
  }

  @MainActor
  private func makeHiddenSamplingFixture() -> (UIWindow, UIView, ChatKeyboardLayoutObserver) {
    let window = UIWindow(frame: CGRect(origin: .zero, size: HostedLayout.compactSize))
    window.isHidden = true
    let container = UIView(frame: window.bounds)
    window.addSubview(container)

    let owner = UIView(frame: window.bounds)
    container.addSubview(owner)

    let observer = ChatKeyboardLayoutObserver(frame: window.bounds)
    container.addSubview(observer)
    observer.setActive(true)
    observer.trackKeyboardLayoutGuide(owner.keyboardLayoutGuide)
    window.layoutIfNeeded()
    return (window, owner, observer)
  }
}

private struct LiftBarMarker: UIViewRepresentable {
  static let identifier = "lift.bar"

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.accessibilityIdentifier = Self.identifier
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {}
}

@MainActor
private final class AdjustableSafeAreaWindow: UIWindow {
  var bottomInset: CGFloat?
  override var safeAreaInsets: UIEdgeInsets {
    guard let bottomInset else { return super.safeAreaInsets }
    var insets = super.safeAreaInsets
    insets.bottom = bottomInset
    return insets
  }
}
