import Foundation
import MC1Services

extension LiveMapViewModel {
  // MARK: - Animation

  func animate(_ entry: RxLogEntryDTO, at start: Date, speed: Double, pass: Int = 0) {
    guard !hiddenPayloadTypes.contains(entry.payloadType) else { return }
    scheduler.schedule(
      route: route(for: entry),
      packetHash: entry.packetHash,
      payloadType: entry.payloadType,
      at: start,
      speed: speed,
      replay: pass
    )
    updateTrailDisplayDate(start)
    lastTrailRefresh = start
  }

  /// Replays the selected packet's streak along each of its routes.
  func highlightSelection() {
    guard isWorkspaceActive, !selectedArrivals.isEmpty else { return }
    animationPass += 1
    let start = now()
    for (arrival, route) in zip(selectedArrivals, selectedArrivals.map(route(for:))) {
      scheduler.schedule(
        route: route,
        packetHash: arrival.packetHash,
        payloadType: arrival.payloadType,
        at: start,
        speed: 1,
        replay: animationPass
      )
    }
    updateTrailDisplayDate(start)
    lastTrailRefresh = start
  }

  // MARK: - Crossing Driver

  /// Runs while the workspace is active. Crossings go to `crossingHandler`, never the renderer.
  func runCrossingDriver() async {
    while !Task.isCancelled {
      tick(at: now())
      let isBusy = !scheduler.animations.isEmpty || isReplayPlaying
      try? await Task.sleep(for: isBusy ? Self.driverInterval : Self.idleDriverInterval)
    }
  }

  /// Feeds replayed arrivals whose time has passed, reports crossings since the last
  /// tick, and periodically prunes finished work.
  func tick(at date: Date) {
    feedReplay(at: date)
    let previous = lastTick ?? date
    lastTick = date
    // A window far wider than the driver's cadence means it was stopped (workspace hidden,
    // app in the background), so those crossings are stale and would sound as one burst.
    let window = date.timeIntervalSince(previous)
    if window > 0, window <= Self.maximumCrossingWindow {
      let crossings = scheduler.crossings(after: previous, through: date)
      if !crossings.isEmpty {
        crossingHandler?(crossings, packetsInFlight(at: date), radioLocation)
      }
    }
    if lastPrune.map({ date.timeIntervalSince($0) >= Self.pruneInterval }) ?? true {
      lastPrune = date
      if scheduler.needsPrune(at: date) {
        scheduler.prune(at: date)
        updateTrailDisplayDate(date)
        lastTrailRefresh = date
      }
    }
    if mode != .paused, scheduler.hasTrails,
       lastTrailRefresh.map({ date.timeIntervalSince($0) >= Self.trailRefreshInterval }) ?? true {
      lastTrailRefresh = date
      updateTrailDisplayDate(date)
    }
  }
}
