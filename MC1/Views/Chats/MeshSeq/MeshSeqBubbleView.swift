import MC1Services
import SwiftUI

struct MeshSeqBubbleView: View {
  private enum Metrics {
    static let playButtonSize: CGFloat = 44
    static let loopButtonSize: CGFloat = 36
    static let rowSpacing: CGFloat = 8
    static let verticalSpacing: CGFloat = 6
    static let pillCornerRadius: CGFloat = 10
    static let bubbleWidth: CGFloat = 248
    static let standardStripWidth: CGFloat = bubbleWidth - playButtonSize - loopButtonSize - rowSpacing * 2
    static let accessibilityStripWidth: CGFloat = bubbleWidth - playButtonSize - rowSpacing
    static let deactivatedOpacity: Double = 0.45
    static let inactiveBarAlpha: Double = 0.38
    static let controlBackdropAlpha: Double = 0.14
  }

  let content: MeshSeqContent
  let target: MeshSeqPlaybackTarget
  let isFromSelf: Bool

  @Environment(\.meshSeqPlayback) private var controller
  @Environment(\.appTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    switch content {
    case let .sequence(summary):
      sequenceView(summary)
    case .unsupported:
      degradedView(L10n.Chats.Chats.Meshseq.unsupported)
    case .damaged:
      degradedView(L10n.Chats.Chats.Meshseq.damaged)
    }
  }

  private func degradedView(_ label: String) -> some View {
    Label(label, systemImage: "music.note.slash")
      .font(.subheadline)
      .foregroundStyle(secondaryColor)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func sequenceView(_ summary: MeshSeqSummary) -> some View {
    let isActive = controller?.activeTarget == target
    let isPlaying = isActive && (controller?.isPlaying == true)
    let effectiveLoop = controller?.resolvedLoop(for: target, defaultLoop: summary.loopByDefault) ?? summary.loopByDefault

    return VStack(alignment: .leading, spacing: Metrics.verticalSpacing) {
      if dynamicTypeSize.isAccessibilitySize {
        HStack(spacing: Metrics.rowSpacing) {
          playButton(summary: summary, isPlaying: isPlaying)
          timelineStrip(summary: summary, isPlaying: isPlaying, width: Metrics.accessibilityStripWidth)
        }
        HStack(spacing: Metrics.rowSpacing) {
          loopButton(summary: summary, isLooping: effectiveLoop)
          metadataLine(summary)
        }
      } else {
        HStack(spacing: Metrics.rowSpacing) {
          playButton(summary: summary, isPlaying: isPlaying)
          timelineStrip(summary: summary, isPlaying: isPlaying, width: Metrics.standardStripWidth)
          loopButton(summary: summary, isLooping: effectiveLoop)
        }
        metadataLine(summary)
      }

      if let message = summary.message, !message.isEmpty {
        Text(verbatim: message)
          .font(.subheadline)
          .foregroundStyle(primaryForeground)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(width: Metrics.bubbleWidth, alignment: .leading)
  }

  private func timelineStrip(summary: MeshSeqSummary, isPlaying: Bool, width: CGFloat) -> some View {
    MeshSeqTimelineStrip(
      waveformBars: summary.waveformBars,
      stripWidth: width,
      accessibilityValue: L10n.Chats.Chats.Meshseq.timelineValue(formattedDuration(summary.durationSeconds), summary.bpm),
      isPlayable: summary.isPlayable,
      isPlaying: isPlaying,
      controller: controller,
      primaryForeground: accentForeground,
      inactiveForeground: accentForeground.opacity(Metrics.inactiveBarAlpha),
      onSeek: { fraction in
        handleSeek(fraction: fraction, summary: summary)
      }
    )
  }

  private func playButton(summary: MeshSeqSummary, isPlaying: Bool) -> some View {
    Button {
      controller?.togglePlay(
        target: target,
        canonicalText: summary.canonicalText,
        defaultLoop: summary.loopByDefault
      )
    } label: {
      Image(systemName: isPlaying ? "stop.fill" : "play.fill")
        .font(.body.weight(.semibold))
        .foregroundStyle(accentForeground)
        .frame(width: Metrics.playButtonSize, height: Metrics.playButtonSize)
        .background(
          Circle()
            .fill(controlBackdrop)
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(!summary.isPlayable)
    .opacity(summary.isPlayable ? 1 : Metrics.deactivatedOpacity)
    .accessibilityLabel(isPlaying ? L10n.Chats.Chats.Meshseq.stop : L10n.Chats.Chats.Meshseq.play)
  }

  private func loopButton(summary: MeshSeqSummary, isLooping: Bool) -> some View {
    Button {
      controller?.toggleLoop(
        target: target,
        canonicalText: summary.canonicalText,
        defaultLoop: summary.loopByDefault
      )
    } label: {
      Image(systemName: "repeat")
        .font(.subheadline.weight(isLooping ? .bold : .regular))
        .foregroundStyle(isLooping ? accentForeground : secondaryColor)
        .frame(width: Metrics.loopButtonSize, height: Metrics.loopButtonSize)
        .background(
          RoundedRectangle(cornerRadius: Metrics.pillCornerRadius, style: .continuous)
            .fill(isLooping ? controlBackdrop : Color.clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!summary.isPlayable)
    .opacity(summary.isPlayable ? 1 : Metrics.deactivatedOpacity)
    .accessibilityLabel(L10n.Chats.Chats.Meshseq.toggleLoop)
    .accessibilityValue(isLooping ? L10n.Chats.Chats.Meshseq.loopOn : L10n.Chats.Chats.Meshseq.loopOff)
  }

  private func metadataLine(_ summary: MeshSeqSummary) -> some View {
    Text(L10n.Chats.Chats.Meshseq.bubbleMetadata(formattedDuration(summary.durationSeconds), summary.bpm))
      .font(.caption.monospacedDigit())
      .foregroundStyle(secondaryColor)
      .lineLimit(1)
  }

  private func handleSeek(fraction: Double, summary: MeshSeqSummary) {
    guard summary.isPlayable, let controller else { return }
    if controller.activeTarget == target, controller.isPlaying {
      controller.seek(to: fraction, for: target)
    } else {
      controller.play(
        target: target,
        canonicalText: summary.canonicalText,
        loop: controller.resolvedLoop(for: target, defaultLoop: summary.loopByDefault),
        initialFraction: fraction
      )
    }
  }

  private var primaryForeground: Color {
    isFromSelf ? .white : .primary
  }

  private var secondaryColor: Color {
    isFromSelf ? .white.opacity(0.82) : .secondary
  }

  private var accentForeground: Color {
    isFromSelf ? .white : theme.accentColor
  }

  private var controlBackdrop: Color {
    isFromSelf ? .white.opacity(Metrics.controlBackdropAlpha) : theme.accentColor.opacity(Metrics.controlBackdropAlpha)
  }

  private func formattedDuration(_ seconds: Double) -> String {
    let rounded = max(0, Int(seconds.rounded()))
    return "\(rounded / 60):\(String(format: "%02d", rounded % 60))"
  }
}
