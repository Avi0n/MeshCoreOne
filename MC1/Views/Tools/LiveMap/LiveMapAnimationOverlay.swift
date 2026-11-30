import SwiftUI

/// Draws trails, streaks, pulses, and arrival ripples over the map. Reads the scheduler
/// for `context.date` and never mutates state while drawing.
struct LiveMapAnimationOverlay: View {
  /// Trails still fade between animations, so the timeline ticks slowly instead of stopping.
  static let trailOnlyInterval: TimeInterval = 1

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let viewModel: LiveMapViewModel
  let projector: LiveMapProjector

  @State private var trailCache = LiveMapTrailPathCache()

  var body: some View {
    let scheduler = viewModel.scheduler
    let isRunning = viewModel.isWorkspaceActive && viewModel.mode != .paused
    let hasAnimations = !scheduler.animations.isEmpty
    let hasTrails = scheduler.hasPendingWork
    let highlighted = Set(viewModel.selectedRoutes.map(LiveMapAnimationScheduler.RouteSignature.init))
    let hiddenTypes = viewModel.hiddenPayloadTypes
    TimelineView(.animation(
      minimumInterval: hasAnimations ? nil : Self.trailOnlyInterval,
      paused: !isRunning || !hasTrails
    )) { timeline in
      let renderer = LiveMapOverlayRenderer(
        projector: projector,
        projectionVersion: projector.version,
        trailCache: trailCache,
        reduceMotion: reduceMotion,
        highlighted: highlighted,
        hiddenTypes: hiddenTypes
      )
      Canvas(rendersAsynchronously: false) { context, size in
        renderer.draw(scheduler: scheduler, in: &context, size: size, at: timeline.date)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
