import MapLibre
import UIKit

extension MC1MapView {
  enum IdleFrameRate {
    static let idleFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: 1)
    static let settleDelay: Duration = .milliseconds(500)
  }

  final class IdleAwareMapView: MLNMapView {
    var onUserActivity: (() -> Void)?
    var onBoundsSizeChange: (() -> Void)?
    var onWindowChange: ((Bool) -> Void)?
    private var lastBoundsSize: CGSize = .zero

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hitView = super.hitTest(point, with: event)
      if hitView != nil, let event, event.type != .hover {
        onUserActivity?()
      }
      return hitView
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds.size != lastBoundsSize {
        lastBoundsSize = bounds.size
        onBoundsSizeChange?()
      }
    }

    override func didMoveToWindow() {
      onWindowChange?(window != nil)
      super.didMoveToWindow()
    }
  }
}

extension MC1MapView.Coordinator {
  func configureIdleFrameRate() {
    idleMapView.onUserActivity = { [weak self] in
      self?.wakeFrameRate()
    }
    idleMapView.onBoundsSizeChange = { [weak self] in
      guard let self else { return }
      self.wakeFrameRate()
      if self.currentShowsGrid, !self.isUserInteracting {
        self.refreshGridShape(mapView: self.mapView)
      }
    }
    idleMapView.onWindowChange = { [weak self] isAttached in
      guard let self else { return }
      if isAttached {
        self.wakeFrameRate()
      } else {
        self.pauseIdleMonitoring()
      }
    }
  }

  func wakeFrameRate() {
    guard !isDismantled else { return }
    idleActivityGeneration &+= 1
    if mapView.preferredFramesPerSecond != .default {
      mapView.preferredFramesPerSecond = .default
    }
    scheduleIdleThrottleIfNeeded()
  }

  func pauseIdleMonitoring() {
    idleTaskToken &+= 1
    idleFrameRateTask?.cancel()
    idleFrameRateTask = nil
  }

  func tearDownIdleFrameRate() {
    pauseIdleMonitoring()
    idleMapView.onUserActivity = nil
    idleMapView.onBoundsSizeChange = nil
    idleMapView.onWindowChange = nil
  }

  private var canEnterIdleFrameRate: Bool {
    guard !isUserInteracting else { return false }
    let hasActiveGesture = mapView.gestureRecognizers?.contains {
      $0.state == .began || $0.state == .changed
    } ?? false
    return !hasActiveGesture
  }

  private func scheduleIdleThrottleIfNeeded() {
    guard !isDismantled, mapView.window != nil, idleFrameRateTask == nil else { return }
    let clock = idleClock
    idleTaskToken &+= 1
    let token = idleTaskToken
    idleFrameRateTask = Task { [weak self] in
      defer {
        if let self, self.idleTaskToken == token {
          self.idleFrameRateTask = nil
        }
      }
      while let self, !Task.isCancelled, !self.isDismantled, self.mapView.window != nil {
        let observedGeneration = self.idleActivityGeneration
        do {
          try await clock.sleep(for: MC1MapView.IdleFrameRate.settleDelay)
        } catch {
          return
        }
        guard !Task.isCancelled, !self.isDismantled, self.mapView.window != nil else { return }
        if self.idleActivityGeneration == observedGeneration, self.canEnterIdleFrameRate {
          self.mapView.preferredFramesPerSecond = MC1MapView.IdleFrameRate.idleFramesPerSecond
          return
        }
      }
    }
  }
}
