import MapLibre
@testable import MC1
import Testing
import UIKit

@Suite("Map idle frame rate and static user location")
@MainActor
struct MapIdleFrameRateTests {
  @Test
  func `map throttles when idle, wakes on interaction, and holds active rate until gesture ends`() async throws {
    let clock = TestClock()
    let coordinator = MC1MapView.Coordinator(idleClock: clock)
    let window = makeWindow(containing: coordinator.mapView)
    defer {
      coordinator.mapView.removeFromSuperview()
      window.isHidden = true
    }

    #expect(coordinator.mapView.preferredFramesPerSecond == .default)
    try await settleToIdle(coordinator, clock: clock)

    coordinator.mapViewRegionIsChanging(coordinator.mapView)
    #expect(coordinator.mapView.preferredFramesPerSecond == .default)

    try await waitForSleeper(clock, count: 1)
    clock.advance(by: MC1MapView.IdleFrameRate.settleDelay)
    try await waitForSleeper(clock, count: 1)
    #expect(coordinator.mapView.preferredFramesPerSecond == .default)

    coordinator.mapView(coordinator.mapView, regionDidChangeWith: .gesturePan, animated: false)
    coordinator.pendingRegionTask?.cancel()
    try await waitForSleeper(clock, count: 1)
    clock.advance(by: MC1MapView.IdleFrameRate.settleDelay)
    // Generation bumped during the first sleep, so one clean settle interval completes idle entry.
    try await settleToIdle(coordinator, clock: clock)
  }

  @Test
  func `detaching from window cancels idle task and reattaching restores default rate`() async throws {
    let clock = TestClock()
    let coordinator = MC1MapView.Coordinator(idleClock: clock)
    let window = makeWindow(containing: coordinator.mapView)
    defer {
      coordinator.mapView.removeFromSuperview()
      window.isHidden = true
    }

    try await waitForSleeper(clock, count: 1)

    coordinator.mapView.removeFromSuperview()
    #expect(coordinator.idleFrameRateTask == nil)
    try await waitUntil("detached map has no parked sleeper") {
      clock.sleeperCount == 0
    }

    coordinator.wakeFrameRate()
    #expect(coordinator.idleFrameRateTask == nil)
    #expect(clock.sleeperCount == 0)

    coordinator.mapView.preferredFramesPerSecond = MC1MapView.IdleFrameRate.idleFramesPerSecond
    window.addSubview(coordinator.mapView)
    #expect(coordinator.mapView.preferredFramesPerSecond == .default)
    try await waitForSleeper(clock, count: 1)
  }

  @Test
  func `touch hit wakes idle map while hover does not`() async throws {
    let clock = TestClock()
    let coordinator = MC1MapView.Coordinator(idleClock: clock)
    let window = makeWindow(containing: coordinator.mapView)
    defer {
      coordinator.mapView.removeFromSuperview()
      window.isHidden = true
    }

    try await settleToIdle(coordinator, clock: clock)

    let center = CGPoint(x: coordinator.mapView.bounds.midX, y: coordinator.mapView.bounds.midY)
    _ = coordinator.mapView.hitTest(center, with: StubEvent(stubType: .hover))
    #expect(coordinator.mapView.preferredFramesPerSecond == MC1MapView.IdleFrameRate.idleFramesPerSecond)
    #expect(coordinator.idleFrameRateTask == nil)

    _ = coordinator.mapView.hitTest(center, with: StubEvent(stubType: .touches))
    #expect(coordinator.mapView.preferredFramesPerSecond == .default)
    try await waitForSleeper(clock, count: 1)
  }

  @Test
  func `user location uses static annotation view with no core animation loops`() throws {
    let coordinator = MC1MapView.Coordinator()
    let mapView = coordinator.mapView
    mapView.delegate = coordinator
    mapView.showsUserLocation = true

    let userLocation = try #require(mapView.userLocation)
    let view = coordinator.mapView(mapView, viewFor: userLocation)
    let staticView = try #require(view as? StaticUserLocationAnnotationView)
    staticView.update()

    #expect(staticView.layer.animationKeys() == nil)
    for sublayer in staticView.layer.sublayers ?? [] {
      #expect(sublayer.animationKeys() == nil)
    }

    let point = MLNPointAnnotation()
    #expect(coordinator.mapView(mapView, viewFor: point) == nil)
  }

  @Test
  func `static user location annotation view disables hit testing across initial and updated states`() throws {
    let coordinator = MC1MapView.Coordinator()
    let mapView = coordinator.mapView
    mapView.delegate = coordinator
    mapView.showsUserLocation = true

    let userLocation = try #require(mapView.userLocation)
    let staticView = try #require(
      coordinator.mapView(mapView, viewFor: userLocation) as? StaticUserLocationAnnotationView
    )
    #expect(staticView.hitTestLayer == nil)

    staticView.update()
    #expect(staticView.hitTestLayer == nil)

    let reusedView = StaticUserLocationAnnotationView(reuseIdentifier: "user-location")
    #expect(reusedView.hitTestLayer == nil)
  }

  private func makeWindow(containing view: UIView) -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
    view.frame = window.bounds
    window.addSubview(view)
    window.makeKeyAndVisible()
    return window
  }

  private func settleToIdle(_ coordinator: MC1MapView.Coordinator, clock: TestClock) async throws {
    try await waitForSleeper(clock, count: 1)
    clock.advance(by: MC1MapView.IdleFrameRate.settleDelay)
    try await waitUntil("map throttles to 1 Hz with no active task") {
      coordinator.mapView.preferredFramesPerSecond == MC1MapView.IdleFrameRate.idleFramesPerSecond
        && coordinator.idleFrameRateTask == nil
        && clock.sleeperCount == 0
    }
  }

  private func waitForSleeper(_ clock: TestClock, count: Int) async throws {
    try await waitUntil("clock sleeper count reaches \(count)") {
      clock.sleeperCount == count
    }
  }

  private final class StubEvent: UIEvent {
    private let stubType: UIEvent.EventType

    init(stubType: UIEvent.EventType) {
      self.stubType = stubType
      super.init()
    }

    override var type: UIEvent.EventType {
      stubType
    }
  }
}
