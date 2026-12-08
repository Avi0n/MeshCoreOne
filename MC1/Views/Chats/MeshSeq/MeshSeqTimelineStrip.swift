import MC1Services
import SwiftUI

struct MeshSeqTimelineStrip: View {
  private enum Metrics {
    static let stripHeight: CGFloat = 36
    static let horizontalInset: CGFloat = 2
    static let verticalInset: CGFloat = 3
    static let barWidth: CGFloat = 1.75
    static let minBarHeight: CGFloat = 2.5
    static let restOpacity: Double = 0.55
    static let playheadWidth: CGFloat = 2
    static let playheadVerticalInset: CGFloat = 2
    static let reduceMotionInterval: TimeInterval = 0.25
    static let accessibleSeekStep: Double = 0.1
  }

  let waveformBars: [Float]
  let stripWidth: CGFloat
  let accessibilityValue: String
  let isPlayable: Bool
  let isPlaying: Bool
  let controller: MeshSeqPlaybackController?
  let primaryForeground: Color
  let inactiveForeground: Color
  let onSeek: (Double) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @GestureState private var dragFraction: Double?

  var body: some View {
    TimelineView(
      .animation(
        minimumInterval: reduceMotion ? Metrics.reduceMotionInterval : nil,
        paused: !isPlaying
      )
    ) { _ in
      let liveFraction: Double = if let dragFraction {
        dragFraction
      } else if isPlaying, let controller {
        controller.progressFraction()
      } else {
        0
      }

      Canvas { context, size in
        draw(in: &context, size: size, progress: liveFraction)
      }
    }
    .frame(width: stripWidth, height: Metrics.stripHeight)
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0)
        .updating($dragFraction) { value, state, _ in
          state = isPlayable ? fraction(for: value.location.x) : nil
        }
        .onEnded { value in
          guard isPlayable else { return }
          onSeek(fraction(for: value.location.x))
        }
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.Chats.Chats.Meshseq.timelineLabel)
    .accessibilityValue(accessibilityValue)
    .accessibilityAdjustableAction { direction in
      guard isPlayable else { return }
      let current = isPlaying ? (controller?.progressFraction() ?? 0) : 0
      switch direction {
      case .increment:
        onSeek(min(1, current + Metrics.accessibleSeekStep))
      case .decrement:
        onSeek(max(0, current - Metrics.accessibleSeekStep))
      @unknown default:
        break
      }
    }
  }

  private func fraction(for x: CGFloat) -> Double {
    min(max(x / max(1, stripWidth), 0), 1)
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, progress: Double) {
    let drawWidth = max(1, size.width - Metrics.horizontalInset * 2)
    let drawHeight = max(1, size.height - Metrics.verticalInset * 2)
    let isScrubbing = isPlayable && dragFraction != nil

    if !waveformBars.isEmpty {
      let centerY = size.height * 0.5
      let barWidth = min(Metrics.barWidth, drawWidth)
      let step: CGFloat = waveformBars.count > 1
        ? max(0, drawWidth - barWidth) / CGFloat(waveformBars.count - 1)
        : 0
      let showProgress = isPlayable && (isPlaying || isScrubbing) && progress > 0
      let activeThreshold = progress * Double(waveformBars.count)

      for (index, amplitude) in waveformBars.enumerated() {
        let clamped = CGFloat(min(max(amplitude, 0), 1))
        let height = Metrics.minBarHeight + clamped * max(0, drawHeight - Metrics.minBarHeight)
        let x = waveformBars.count == 1
          ? Metrics.horizontalInset + max(0, drawWidth - barWidth) * 0.5
          : Metrics.horizontalInset + CGFloat(index) * step
        let rect = CGRect(x: x, y: centerY - height * 0.5, width: barWidth, height: height)
        let baseColor = showProgress && Double(index) < activeThreshold ? primaryForeground : inactiveForeground
        let color = clamped > 0 ? baseColor : baseColor.opacity(Metrics.restOpacity)
        context.fill(Path(roundedRect: rect, cornerRadius: barWidth * 0.5), with: .color(color))
      }
    }

    if isScrubbing {
      let playheadX = Metrics.horizontalInset + drawWidth * CGFloat(progress)
      let maxCursorX = max(Metrics.horizontalInset, size.width - Metrics.horizontalInset - Metrics.playheadWidth)
      let cursorRect = CGRect(
        x: min(max(Metrics.horizontalInset, playheadX - Metrics.playheadWidth * 0.5), maxCursorX),
        y: Metrics.playheadVerticalInset,
        width: Metrics.playheadWidth,
        height: max(1, size.height - Metrics.playheadVerticalInset * 2)
      )
      context.fill(Path(roundedRect: cursorRect, cornerRadius: 1), with: .color(primaryForeground))
    }
  }
}
