import MC1Services
import SwiftUI

struct ChannelRichDraftPreviewStrip: View, Equatable {
  private static let borderWidth: CGFloat = 1
  private static let thumbnailSize: CGFloat = 44
  private static let thumbnailCornerRadius: CGFloat = 8
  private static let thumbnailInset: CGFloat = 2
  private static let contentSpacing: CGFloat = 12
  private static let statusSpacing: CGFloat = 2
  private static let errorIconSpacing: CGFloat = 4
  private static let clearTouchTargetSize: CGFloat = 44
  private static let horizontalPadding: CGFloat = 12
  private static let verticalPadding: CGFloat = 8
  private static let errorGlassTintOpacity: Double = 0.14
  private static let errorBorderOpacity: Double = 0.4

  let draft: ChannelRichDraft
  let playbackScope: MeshSeqPlaybackScope
  let isReady: Bool
  let onClear: () -> Void

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.draft == rhs.draft
      && lhs.playbackScope == rhs.playbackScope
      && lhs.isReady == rhs.isReady
  }

  private var usesOpaqueChrome: Bool {
    reduceTransparency || colorSchemeContrast == .increased
  }

  var body: some View {
    let status = Status(draft: draft, isReady: isReady)
    HStack(spacing: Self.contentSpacing) {
      leadingSlot(isError: status.isError)

      statusLabels(status)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.accessibilityLabel)
        .accessibilityValue(status.accessibilityValue)

      Button(action: onClear) {
        Image(systemName: "xmark.circle.fill")
          .font(.title3)
          .symbolRenderingMode(.hierarchical)
          .foregroundStyle(.secondary)
          .frame(width: Self.clearTouchTargetSize, height: Self.clearTouchTargetSize)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(status.clearLabel)
    }
    .padding(.leading, Self.horizontalPadding)
    .padding(.trailing, Self.statusSpacing)
    .padding(.vertical, Self.verticalPadding)
    .previewStripBackground(
      isError: status.isError,
      usesOpaqueChrome: usesOpaqueChrome,
      borderWidth: Self.borderWidth,
      errorGlassTintOpacity: Self.errorGlassTintOpacity,
      errorBorderOpacity: Self.errorBorderOpacity
    )
  }

  @ViewBuilder
  private func leadingSlot(isError: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: Self.thumbnailCornerRadius)
    switch draft {
    case let .mcoImage(imageDraft):
      if let content = imageDraft.previewContent {
        MCOImageRenderer(content: content)
          .padding(Self.thumbnailInset)
          .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
          .background(Color(.secondarySystemBackground), in: shape)
          .overlay {
            shape.strokeBorder(.secondary, lineWidth: Self.borderWidth)
          }
          .accessibilityHidden(true)
      } else {
        placeholderIcon("photo.badge.exclamationmark", isError: isError, shape: shape)
      }
    case let .meshSeq(seqDraft):
      if case let .sequence(summary) = seqDraft.previewContent, summary.isPlayable {
        MeshSeqDraftAuditionButton(
          summary: summary,
          target: .draft(scope: playbackScope),
          size: Self.thumbnailSize,
          cornerRadius: Self.thumbnailCornerRadius,
          borderWidth: Self.borderWidth
        )
      } else {
        placeholderIcon("music.note.slash", isError: isError, shape: shape)
      }
    }
  }

  private func placeholderIcon(
    _ systemName: String,
    isError: Bool,
    shape: RoundedRectangle
  ) -> some View {
    Image(systemName: systemName)
      .font(.title3)
      .foregroundStyle(isError ? Color.red : Color.secondary)
      .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
      .background(Color(.secondarySystemBackground), in: shape)
      .overlay {
        shape.strokeBorder(Color(.separator), lineWidth: Self.borderWidth)
      }
      .accessibilityHidden(true)
  }

  private var hasPreviewContent: Bool {
    switch draft {
    case let .mcoImage(imageDraft):
      imageDraft.previewContent != nil
    case let .meshSeq(seqDraft):
      seqDraft.previewContent != nil
    }
  }

  private func statusLabels(_ status: Status) -> some View {
    VStack(alignment: .leading, spacing: Self.statusSpacing) {
      if status.isError, hasPreviewContent {
        HStack(alignment: .firstTextBaseline, spacing: Self.errorIconSpacing) {
          Image(systemName: "exclamationmark.circle.fill")
            .font(.subheadline)
            .foregroundStyle(.red)
            .accessibilityHidden(true)
          Text(status.primaryText)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.red)
            .lineLimit(2)
        }
      } else {
        Text(status.primaryText)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(status.isError ? .red : .primary)
          .lineLimit(2)
      }
      if let secondaryText = status.secondaryText {
        Text(secondaryText)
          .font(.caption2)
          .monospacedDigit()
          .foregroundStyle(status.isError ? .red : .secondary)
      }
    }
  }

  private struct Status {
    let isError: Bool
    let primaryText: String
    let secondaryText: String?
    let accessibilityLabel: String
    let accessibilityValue: String
    let clearLabel: String

    private init(
      isError: Bool,
      primaryText: String,
      secondaryText: String?,
      accessibilityLabel: String,
      accessibilityValue: String,
      clearLabel: String
    ) {
      self.isError = isError
      self.primaryText = primaryText
      self.secondaryText = secondaryText
      self.accessibilityLabel = accessibilityLabel
      self.accessibilityValue = accessibilityValue
      self.clearLabel = clearLabel
    }

    init(draft: ChannelRichDraft, isReady: Bool) {
      switch draft {
      case let .mcoImage(imageDraft):
        self.init(mcoImage: imageDraft, isReady: isReady)
      case let .meshSeq(seqDraft):
        self.init(meshSeq: seqDraft, isReady: isReady)
      }
    }

    private init(mcoImage draft: MCOImageChannelDraft, isReady: Bool) {
      let clear = L10n.Chats.Chats.Mcoimg.clearComposer
      switch draft {
      case .damaged:
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Mcoimg.damaged,
          secondaryText: nil,
          accessibilityLabel: L10n.Chats.Chats.Mcoimg.damaged,
          accessibilityValue: "",
          clearLabel: clear
        )
      case .unsupported:
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Mcoimg.unsupported,
          secondaryText: nil,
          accessibilityLabel: L10n.Chats.Chats.Mcoimg.unsupported,
          accessibilityValue: "",
          clearLabel: clear
        )
      case .requiresChannelDataFirmware:
        let msg = L10n.Localizable.Error.MessageService.channelDataUnsupported
        self.init(
          isError: true,
          primaryText: msg,
          secondaryText: nil,
          accessibilityLabel: msg,
          accessibilityValue: "",
          clearLabel: clear
        )
      case let .oversized(byteCount, maxBytes):
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Mcoimg.tooLargeInline,
          secondaryText: "\(byteCount)/\(maxBytes)",
          accessibilityLabel: L10n.Chats.Chats.Mcoimg.composerBudget(byteCount, maxBytes),
          accessibilityValue: L10n.Chats.Chats.Mcoimg.tooLargeInline,
          clearLabel: clear
        )
      case let .datagram(_, byteCount, maxBytes), let .groupText(_, byteCount, maxBytes):
        let isOverLimit = isReady && byteCount > maxBytes
        self.init(
          isError: isOverLimit,
          primaryText: isOverLimit ? L10n.Chats.Chats.Mcoimg.tooLargeInline : L10n.Chats.Chats.Mcoimg.composerTitle,
          secondaryText: isReady ? "\(byteCount)/\(maxBytes)" : nil,
          accessibilityLabel: isReady
            ? L10n.Chats.Chats.Mcoimg.composerBudget(byteCount, maxBytes)
            : L10n.Chats.Chats.Mcoimg.composerTitle,
          accessibilityValue: isOverLimit ? L10n.Chats.Chats.Mcoimg.tooLargeInline : "",
          clearLabel: clear
        )
      }
    }

    private init(meshSeq draft: MeshSeqChannelDraft, isReady: Bool) {
      let clear = L10n.Chats.Chats.Meshseq.clearComposer
      switch draft {
      case .damaged:
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Meshseq.damaged,
          secondaryText: nil,
          accessibilityLabel: L10n.Chats.Chats.Meshseq.damaged,
          accessibilityValue: "",
          clearLabel: clear
        )
      case .unsupported:
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Meshseq.unsupported,
          secondaryText: nil,
          accessibilityLabel: L10n.Chats.Chats.Meshseq.unsupported,
          accessibilityValue: "",
          clearLabel: clear
        )
      case .requiresChannelDataFirmware:
        let msg = L10n.Localizable.Error.MessageService.channelDataUnsupported
        self.init(
          isError: true,
          primaryText: msg,
          secondaryText: nil,
          accessibilityLabel: msg,
          accessibilityValue: "",
          clearLabel: clear
        )
      case let .oversized(byteCount, maxBytes):
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Meshseq.tooLargeInline,
          secondaryText: "\(byteCount)/\(maxBytes)",
          accessibilityLabel: L10n.Chats.Chats.Meshseq.composerBudget(byteCount, maxBytes),
          accessibilityValue: L10n.Chats.Chats.Meshseq.tooLargeInline,
          clearLabel: clear
        )
      case let .datagram(content, byteCount, maxBytes), let .groupText(content, byteCount, maxBytes):
        let isOverLimit = isReady && byteCount > maxBytes
        let titleText: String = if isOverLimit {
          L10n.Chats.Chats.Meshseq.tooLargeInline
        } else if case let .sequence(summary) = content, let message = summary.message, !message.isEmpty {
          message
        } else {
          L10n.Chats.Chats.Meshseq.composerTitle
        }
        self.init(
          isError: isOverLimit,
          primaryText: titleText,
          secondaryText: isReady ? "\(byteCount)/\(maxBytes)" : nil,
          accessibilityLabel: isReady
            ? L10n.Chats.Chats.Meshseq.composerBudget(byteCount, maxBytes)
            : titleText,
          accessibilityValue: isOverLimit ? L10n.Chats.Chats.Meshseq.tooLargeInline : "",
          clearLabel: clear
        )
      }
    }
  }
}

private struct MeshSeqDraftAuditionButton: View {
  let summary: MeshSeqSummary
  let target: MeshSeqPlaybackTarget
  let size: CGFloat
  let cornerRadius: CGFloat
  let borderWidth: CGFloat

  @Environment(\.meshSeqPlayback) private var controller
  @Environment(\.appTheme) private var theme

  var body: some View {
    let isPlaying = controller?.isPlaying == true && controller?.activeTarget == target
    let shape = RoundedRectangle(cornerRadius: cornerRadius)

    Button {
      controller?.togglePlay(
        target: target,
        canonicalText: summary.canonicalText,
        defaultLoop: false
      )
    } label: {
      Image(systemName: isPlaying ? "stop.fill" : "play.fill")
        .font(.headline)
        .foregroundStyle(theme.accentColor)
        .frame(width: size, height: size)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay {
          shape.strokeBorder(theme.accentColor.opacity(0.45), lineWidth: borderWidth)
        }
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isPlaying ? L10n.Chats.Chats.Meshseq.stop : L10n.Chats.Chats.Meshseq.play)
  }
}

private extension View {
  @ViewBuilder
  func previewStripBackground(
    isError: Bool,
    usesOpaqueChrome: Bool,
    borderWidth: CGFloat,
    errorGlassTintOpacity: Double,
    errorBorderOpacity: Double
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: ChatInputMetrics.fieldCornerRadius)
    if #available(iOS 26.0, *), !usesOpaqueChrome {
      glassEffect(
        isError ? .regular.tint(.red.opacity(errorGlassTintOpacity)) : .regular,
        in: .rect(cornerRadius: ChatInputMetrics.fieldCornerRadius)
      )
    } else {
      background(Color(.secondarySystemBackground), in: shape)
        .overlay {
          shape.strokeBorder(
            isError ? Color.red.opacity(errorBorderOpacity) : Color(.separator),
            lineWidth: borderWidth
          )
        }
    }
  }
}
