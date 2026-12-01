import MC1Services
import SwiftUI
import UIKit

/// Fragment-level view that renders the inline-image slot of a message bubble.
/// Reserves correct height before bytes arrive using `InlineImage.cachedAspect`
/// (falling back to 16:9), so the bubble does not jump when the image loads.
struct InlineImageFragmentView: View {
  let inlineImage: InlineImage
  let isOutgoing: Bool
  let imageResolver: (ImageReference) -> UIImage?
  let onTap: () -> Void
  let onRetry: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var minHeight: CGFloat = RichPreviewMetrics.minHeroHeight
  @ScaledMetric(relativeTo: .body) private var maxHeight: CGFloat = RichPreviewMetrics.maxHeroHeight

  private static let crossFadeDuration: Double = 0.2
  private static let skeletonCornerRadius: CGFloat = RichPreviewMetrics.cornerRadius
  private static let retryIconSpacing: CGFloat = 8
  private static let retryForegroundOpacity: Double = 0.7

  private enum Phase: Equatable {
    case skeleton
    case loaded
    case failed
    case none
  }

  private enum ContentState {
    case skeleton
    case loaded(image: UIImage, isGIF: Bool)
    case failed
    case none

    var phase: Phase {
      switch self {
      case .skeleton: .skeleton
      case .loaded: .loaded
      case .failed: .failed
      case .none: .none
      }
    }
  }

  private var aspect: Double {
    inlineImage.cachedAspect ?? RichPreviewMetrics.fallbackAspect
  }

  private var contentState: ContentState {
    switch inlineImage.state {
    case .idle, .loading:
      .skeleton
    case let .loaded(ref, isGIF):
      if let image = imageResolver(ref) {
        .loaded(image: image, isGIF: isGIF)
      } else {
        .skeleton
      }
    case .failed:
      .failed
    case .disabled:
      .none
    }
  }

  var body: some View {
    let state = contentState

    // No card chrome here: the inline image is edge-to-edge in the bubble
    // box, which supplies the rounding and the surface, so the reserved
    // frame carries no corner clip or background of its own.
    RichPreviewCard(
      aspect: CGFloat(aspect),
      minHeight: minHeight,
      maxHeight: maxHeight
    ) {
      ZStack {
        switch state {
        case .skeleton:
          PreviewSkeleton()
            .transition(.opacity)
        case let .loaded(image, isGIF):
          InlineImageView(
            image: image,
            isGIF: isGIF,
            autoPlayGIFs: inlineImage.autoPlayGIFs,
            isEmbedded: true,
            onTap: onTap
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .transition(.opacity)
        case .failed:
          retryLayer
            .transition(.opacity)
        case .none:
          EmptyView()
        }
      }
      .animation(
        reduceMotion ? nil : .easeOut(duration: Self.crossFadeDuration),
        value: state.phase
      )
    }
  }

  private var retryLayer: some View {
    Button(action: onRetry) {
      ZStack {
        RoundedRectangle(cornerRadius: Self.skeletonCornerRadius, style: .continuous)
          .fill(Color(.tertiarySystemFill))
        HStack(spacing: Self.retryIconSpacing) {
          Image(systemName: "arrow.clockwise")
            .foregroundStyle(isOutgoing ? .white.opacity(Self.retryForegroundOpacity) : .secondary)
          Text(L10n.Chats.Chats.InlineImage.tapToRetry)
            .font(.subheadline)
            .foregroundStyle(isOutgoing ? .white.opacity(Self.retryForegroundOpacity) : .secondary)
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(L10n.Chats.Chats.InlineImage.failedLabel)
    .accessibilityHint(L10n.Chats.Chats.InlineImage.retryHint)
  }
}
