import SwiftUI

/// Draws active streaks, pulses, and arrival ripples over the map. Reads the scheduler
/// for `context.date` and never mutates state while drawing.
struct LiveMapAnimationOverlay: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  let viewModel: LiveMapViewModel
  let projector: LiveMapProjector

  var body: some View {
    let scheduler = viewModel.scheduler
    let isRunning = viewModel.isWorkspaceActive && viewModel.mode != .paused
    let hiddenTypes = viewModel.hiddenPayloadTypes
    TimelineView(.animation(minimumInterval: nil, paused: !isRunning || scenePhase != .active)) { timeline in
      let renderer = LiveMapOverlayRenderer(
        projector: projector,
        reduceMotion: reduceMotion,
        hiddenTypes: hiddenTypes
      )
      Canvas(rendersAsynchronously: false) { context, size in
        _ = projector.version
        renderer.draw(scheduler: scheduler, in: &context, size: size, at: timeline.date)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
