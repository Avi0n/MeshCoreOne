import MC1Services
import SwiftUI

/// Compact inline preview and wire-budget status shown above the channel input bar for MCOimg drafts.
struct ChannelMCOImagePreviewStrip: View, Equatable {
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

  let draft: MCOImageChannelDraft
  let isReady: Bool
  let onClear: () -> Void

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.draft == rhs.draft && lhs.isReady == rhs.isReady
  }

  private var usesOpaqueChrome: Bool {
    reduceTransparency || colorSchemeContrast == .increased
  }

  var body: some View {
    let status = Status(draft: draft, isReady: isReady)
    HStack(spacing: Self.contentSpacing) {
      HStack(spacing: Self.contentSpacing) {
        thumbnail(isError: status.isError)
        statusLabels(status)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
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
      .accessibilityLabel(L10n.Chats.Chats.Mcoimg.clearComposer)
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
  private func thumbnail(isError: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: Self.thumbnailCornerRadius)
    if let content = draft.previewContent {
      MCOImageRenderer(content: content)
        .padding(Self.thumbnailInset)
        .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay {
          shape.strokeBorder(.secondary, lineWidth: Self.borderWidth)
        }
    } else {
      Image(systemName: "photo.badge.exclamationmark")
        .font(.title3)
        .foregroundStyle(isError ? Color.red : Color.secondary)
        .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay {
          shape.strokeBorder(Color(.separator), lineWidth: Self.borderWidth)
        }
    }
  }

  private func statusLabels(_ status: Status) -> some View {
    VStack(alignment: .leading, spacing: Self.statusSpacing) {
      if status.isError, draft.previewContent != nil {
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

    private init(
      isError: Bool,
      primaryText: String,
      secondaryText: String?,
      accessibilityLabel: String,
      accessibilityValue: String
    ) {
      self.isError = isError
      self.primaryText = primaryText
      self.secondaryText = secondaryText
      self.accessibilityLabel = accessibilityLabel
      self.accessibilityValue = accessibilityValue
    }

    private init(error message: String) {
      self.init(
        isError: true,
        primaryText: message,
        secondaryText: nil,
        accessibilityLabel: message,
        accessibilityValue: ""
      )
    }

    init(draft: MCOImageChannelDraft, isReady: Bool) {
      switch draft {
      case .damaged:
        self.init(error: L10n.Chats.Chats.Mcoimg.damaged)
      case .unsupported:
        self.init(error: L10n.Chats.Chats.Mcoimg.unsupported)
      case .requiresChannelDataFirmware:
        self.init(error: L10n.Localizable.Error.MessageService.channelDataUnsupported)
      case let .oversized(byteCount, maxBytes):
        self.init(
          isError: true,
          primaryText: L10n.Chats.Chats.Mcoimg.tooLargeInline,
          secondaryText: "\(byteCount)/\(maxBytes)",
          accessibilityLabel: L10n.Chats.Chats.Mcoimg.composerBudget(byteCount, maxBytes),
          accessibilityValue: L10n.Chats.Chats.Mcoimg.tooLargeInline
        )
      case let .datagram(_, byteCount, maxBytes), let .groupText(_, byteCount, maxBytes):
        let isOverLimit = isReady && byteCount > maxBytes
        self.init(
          isError: isOverLimit,
          primaryText: isOverLimit ? L10n.Chats.Chats.Mcoimg.tooLargeInline : L10n.Chats.Chats.Mcoimg.composerTitle,
          secondaryText: isReady ? "\(byteCount)/\(maxBytes)" : L10n.Chats.Chats.Input.requiresConnection,
          accessibilityLabel: isReady
            ? L10n.Chats.Chats.Mcoimg.composerBudget(byteCount, maxBytes)
            : L10n.Chats.Chats.Mcoimg.composerTitle,
          accessibilityValue: !isReady
            ? L10n.Chats.Chats.Input.requiresConnection
            : (isOverLimit ? L10n.Chats.Chats.Mcoimg.tooLargeInline : "")
        )
      }
    }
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
