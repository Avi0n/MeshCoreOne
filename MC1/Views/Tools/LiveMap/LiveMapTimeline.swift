import SwiftUI

/// The traffic ruler under a fixed center playhead. It holds no position of its own: the model places
/// it at rest, and only a user drag feeds its position back. The scroll view scrolls empty content
/// padded by half a width each side, so its content offset is the ruler position under the playhead.
struct LiveMapTimeline: View {
  static let minimumHitHeight: CGFloat = 44
  private static let playheadWidth: CGFloat = 2
  private static let captionSpacing: CGFloat = 2
  /// Distance from Now that still counts as resting on it.
  private static let nowTolerance: CGFloat = 1

  @ScaledMetric(relativeTo: .caption) private var barHeight: CGFloat = 22

  let viewModel: LiveMapViewModel
  /// The Replay playhead, or nil in Live.
  let playheadTime: Date?

  @State private var position = ScrollPosition()
  @State private var width: CGFloat = 0
  /// The ruler position under the playhead.
  @State private var rulerX: CGFloat = 0
  @State private var isUserDriving = false
  /// The bar under the playhead, so a drag ticks once for each bar it passes.
  @State private var barUnderPlayhead: Int?
  @State private var hapticTrigger = 0

  private var model: LiveMapTimelineModel {
    viewModel.timeline
  }

  private var isLive: Bool {
    !viewModel.mode.isReplay
  }

  private var rulerHeight: CGFloat {
    max(Self.minimumHitHeight, barHeight)
  }

  var body: some View {
    VStack(spacing: Self.captionSpacing) {
      ruler
      caption
    }
    .accessibilityElement()
    .accessibilityLabel(L10n.Tools.Tools.LiveMap.Accessibility.scrubber)
    .accessibilityValue(accessibilityValue)
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: viewModel.stepReplay(forward: true)
      case .decrement: viewModel.stepReplay(forward: false)
      @unknown default: break
      }
    }
    .accessibilityAction(named: L10n.Tools.Tools.LiveMap.Accessibility.openReplay) {
      viewModel.beginScrubFromLive()
    }
    .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
  }

  // MARK: - Ruler

  private var ruler: some View {
    let model = model
    return ScrollView(.horizontal) {
      Color.clear
        .frame(width: model.totalWidth + width, height: rulerHeight)
    }
    .scrollIndicators(.hidden)
    .contentMargins(.horizontal, 0, for: .scrollContent)
    .scrollPosition($position)
    .scrollTargetBehavior(SnapBehavior(packetXs: model.packetXs, nowX: model.isEmpty ? nil : model.totalWidth))
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, offset in
      rulerMoved(to: offset)
    }
    .onScrollPhaseChange { _, phase in
      phaseChanged(to: phase)
    }
    .frame(height: rulerHeight)
    .background {
      RulerBars(model: model, rulerX: rulerX, barHeight: barHeight)
    }
    .overlay {
      Capsule()
        .fill(.tint)
        .frame(width: Self.playheadWidth)
        .allowsHitTesting(false)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .onChange(of: width) { placeRuler() }
    .onChange(of: model) { placeRuler() }
    .onChange(of: playheadTime) { placeRuler() }
    .onChange(of: isLive) { placeRuler() }
    .onAppear { placeRuler() }
  }

  private var caption: some View {
    Group {
      if let playheadTime {
        Text(playheadTime, format: .relative(presentation: .named))
      } else {
        Text(L10n.Tools.Tools.LiveMap.now)
      }
    }
    .font(.caption2.weight(.semibold))
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .frame(maxWidth: .infinity)
  }

  private var accessibilityValue: String {
    guard let playheadTime else { return L10n.Tools.Tools.LiveMap.now }
    return playheadTime.formatted(date: .abbreviated, time: .standard)
  }

  // MARK: - Position

  /// Places the ruler from the model's state. A scroll view ignores programmatic scrolls
  /// while the user scrolls it, so this runs only at rest and again when a scroll settles.
  private func placeRuler() {
    guard !isUserDriving, width > 0 else { return }
    let target = isLive ? model.totalWidth : playheadTime.map(model.x(of:))
    if let target {
      position.scrollTo(x: target)
    }
  }

  private func rulerMoved(to x: CGFloat) {
    rulerX = x
    guard isUserDriving, viewModel.mode.isReplay, let date = model.date(atX: x) else { return }
    viewModel.scrub(to: date)
    let bar = model.bucketIndex(atX: x)
    if bar != barUnderPlayhead {
      barUnderPlayhead = bar
      if bar != nil {
        hapticTrigger += 1
      }
    }
  }

  private func phaseChanged(to phase: ScrollPhase) {
    if phase == .interacting, !isUserDriving {
      isUserDriving = true
      barUnderPlayhead = model.bucketIndex(atX: rulerX)
      if isLive {
        viewModel.beginScrubFromLive()
        hapticTrigger += 1
      } else {
        viewModel.suspendPlaybackForScrub()
      }
    } else if phase == .idle {
      if isUserDriving {
        isUserDriving = false
        if !model.isEmpty, abs(rulerX - model.totalWidth) <= Self.nowTolerance {
          viewModel.returnFromReplay()
        } else {
          viewModel.resumePlaybackAfterScrub()
        }
      }
      placeRuler()
    }
  }
}

// MARK: - Snapping

/// Ends a flick on the nearest packet, or on Now. The target's origin is the ruler position
/// under the playhead.
private struct SnapBehavior: ScrollTargetBehavior {
  let packetXs: [CGFloat]
  let nowX: CGFloat?

  func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
    target.rect.origin.x = LiveMapTimelineModel.snapTarget(for: target.rect.minX, packetXs: packetXs, nowX: nowX)
  }
}

// MARK: - Bars

/// The visible stretch of the ruler, centered on `rulerX`: its traffic bars and any idle breaks.
private struct RulerBars: View {
  private static let barSpacing: CGFloat = 1
  private static let minimumBarHeight: CGFloat = 2
  private static let gapDash: [CGFloat] = [2, 2]
  private static let gapLineWidth: CGFloat = 1

  let model: LiveMapTimelineModel
  let rulerX: CGFloat
  let barHeight: CGFloat

  var body: some View {
    Canvas { context, size in
      let leading = rulerX - size.width / 2
      let visible = leading..<(leading + size.width)
      let maximum = CGFloat(max(1, model.maximumCount))
      for bucket in model.bucketsOverlapping(visible) {
        let height = max(Self.minimumBarHeight, barHeight * CGFloat(bucket.count) / maximum)
        let rect = CGRect(
          x: bucket.x - leading,
          y: size.height - height,
          width: max(Self.barSpacing, bucket.width - Self.barSpacing),
          height: height
        )
        context.fill(Path(roundedRect: rect, cornerRadius: Self.barSpacing), with: .color(.secondary))
      }
      for gap in model.gapsOverlapping(visible) {
        let x = gap.x - leading + LiveMapTimelineModel.gapWidth / 2
        var path = Path()
        path.move(to: CGPoint(x: x, y: size.height - barHeight))
        path.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(path, with: .color(.secondary), style: StrokeStyle(lineWidth: Self.gapLineWidth, dash: Self.gapDash))
        let label = Text(L10n.Tools.Tools.LiveMap.Replay.gap(LiveMapTimeline.durationText(gap.duration)))
          .font(.caption2)
          .foregroundStyle(.secondary)
        context.draw(label, at: CGPoint(x: x, y: size.height - barHeight), anchor: .bottom)
      }
    }
    .accessibilityHidden(true)
  }
}

extension LiveMapTimeline {
  static func durationText(_ duration: TimeInterval) -> String {
    Duration.seconds(duration).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
  }
}
