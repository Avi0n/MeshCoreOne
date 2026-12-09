import MC1Services
import SwiftUI

/// Top padding for same-cluster follow-ups (no timestamp). `ChatTiledView` has no cell spacing.
private let sameClusterPaddingTop: CGFloat = 2

/// Message bubble for room server messages
struct RoomMessageBubble: View {
  let message: RoomMessageDTO
  let showTimestamp: Bool
  let showSenderName: Bool
  let showAvatar: Bool
  var translation: MessageTranslationChrome?
  var meshSeqs: [MeshSeqContent] = []
  var proseText: String?
  var formattedProse: AttributedString?
  var playbackScope: MeshSeqPlaybackScope?
  var onRetry: (() -> Void)?
  var onLongPress: ((RoomMessageDTO) -> Void)?
  var onTranslationAction: (() -> Void)?
  var onToggleMeshSeqPlayback: ((Int, String, Bool) -> Void)?
  var onToggleMeshSeqLoop: ((Int, String, Bool) -> Void)?

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.appTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.openURL) private var openURL

  @State private var isLongPressing = false
  @State private var longPressTrigger = 0

  private var isFromSelf: Bool {
    message.isFromSelf
  }

  var body: some View {
    let mcoImage = MCOImageCodec.content(from: message.text)
    let resolvedProse = proseText ?? MeshSeqCodec.proseExcludingSequences(from: message.text)
    let visible = MessageVisibleBody(stored: resolvedProse, translation: translation)
    let isPureSequence = !meshSeqs.isEmpty && resolvedProse.isEmpty
    let formatted = (mcoImage == nil && !isPureSequence && visible.plainText == nil)
      ? (formattedProse ?? formattedBodyText(for: resolvedProse))
      : AttributedString()
    VStack(spacing: 4) {
      if showTimestamp {
        makeTimestampView()
      }

      HStack(alignment: .bottom, spacing: 8) {
        if isFromSelf {
          Spacer(minLength: 60)
        }

        VStack(alignment: isFromSelf ? .trailing : .leading, spacing: 2) {
          makeBubbleContent(
            mcoImage: mcoImage,
            meshSeqs: meshSeqs,
            resolvedProse: resolvedProse,
            formattedBodyText: formatted,
            visibleBody: visible
          )
          makeStatusIndicator()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenLabel(mcoImage: mcoImage, meshSeqs: meshSeqs, visible: visible))
        .accessibilityIdentifier(ChatScrollConstants.messageAccessibilityIdentifier(message.id))
        .accessibilityAction {
          onLongPress?(message)
        }
        .accessibilityActions {
          if let chrome = visible.translation {
            switch chrome.phase {
            case .offer:
              Button(L10n.Chats.Chats.Message.Action.translate) {
                onTranslationAction?()
              }
            case .showing:
              Button(L10n.Chats.Chats.Message.Action.showOriginal) {
                onTranslationAction?()
              }
            case .inProgress:
              EmptyView()
            }
          }
          if accessibilityShowsRetryAction {
            Button(L10n.Chats.Chats.Message.Action.retry) { performAccessibilityRetry() }
          }
          ForEach(Array(meshSeqs.enumerated()), id: \.offset) { index, sequence in
            if case let .sequence(summary) = sequence, summary.isPlayable {
              Button(L10n.Chats.Chats.Meshseq.togglePlayback) {
                onToggleMeshSeqPlayback?(index, summary.canonicalText, summary.loopByDefault)
              }
              Button(L10n.Chats.Chats.Meshseq.toggleLoop) {
                onToggleMeshSeqLoop?(index, summary.canonicalText, summary.loopByDefault)
              }
            }
          }
          ForEach(accessibilityLinkActions(formatted: formatted)) { action in
            Button(action.name) { openURL(action.url) }
          }
        }

        if !isFromSelf {
          Spacer(minLength: 60)
        }
      }
      .padding(.horizontal)
      .padding(.top, showTimestamp ? 0 : sameClusterPaddingTop)
    }
  }

  // MARK: - Subviews

  private func makeTimestampView() -> some View {
    TimestampView(date: message.date)
  }

  private var visibleBody: MessageVisibleBody {
    let resolvedProse = proseText ?? MeshSeqCodec.proseExcludingSequences(from: message.text)
    return MessageVisibleBody(stored: resolvedProse, translation: translation)
  }

  var accessibilityMessageLabel: String {
    let parsed = MeshSeqCodec.parsedSequenceMessage(from: message.text)
    let resolvedMeshSeqs = meshSeqs.isEmpty ? (parsed?.contents ?? []) : meshSeqs
    let resolvedProse = proseText ?? parsed?.proseText ?? message.text
    return spokenLabel(
      mcoImage: MCOImageCodec.content(from: message.text),
      meshSeqs: resolvedMeshSeqs,
      visible: MessageVisibleBody(stored: resolvedProse, translation: translation)
    )
  }

  private func spokenLabel(
    mcoImage: MCOImageContent?,
    meshSeqs: [MeshSeqContent],
    visible: MessageVisibleBody
  ) -> String {
    let body: String
    if let imageLabel = mcoImage?.accessibilityLabel {
      body = imageLabel
    } else if !meshSeqs.isEmpty {
      var parts: [String] = []
      if !visible.spokenText.isEmpty {
        parts.append(visible.spokenText)
      }
      parts.append(contentsOf: meshSeqs.map(\.accessibilityLabel))
      body = parts.joined(separator: ", ")
    } else {
      body = visible.spokenText
    }
    if isFromSelf {
      return "\(body), \(message.accessibilityStatusLabel)"
    }
    return "\(message.authorDisplayName): \(body)"
  }

  var accessibilityShowsRetryAction: Bool {
    message.status == .failed && onRetry != nil
  }

  func performAccessibilityRetry() {
    onRetry?()
  }

  func accessibilityLinkActions(formatted: AttributedString) -> [MessageLinkAccessibility.Action] {
    MessageLinkAccessibility.actions(previewURL: nil, formatted: formatted)
  }

  private func formattedBodyText(for resolvedProse: String) -> AttributedString {
    MessageText.buildFormattedText(
      text: resolvedProse,
      isOutgoing: isFromSelf,
      currentUserName: nil,
      isHighContrast: colorSchemeContrast == .increased,
      outgoingTextColor: theme.outgoingTextColor,
      hashtagColor: theme.hashtagColor,
      identityGamut: theme.identityGamut,
      identityBackgroundLuminances: theme.avatarSurfaceLuminances(
        colorScheme: colorScheme,
        contrast: colorSchemeContrast
      ),
      stripMeshSeqTokens: proseText == nil
    ).text
  }

  private func makeBubbleContent(
    mcoImage: MCOImageContent?,
    meshSeqs: [MeshSeqContent],
    resolvedProse: String,
    formattedBodyText: AttributedString,
    visibleBody: MessageVisibleBody
  ) -> some View {
    BubbleContent(
      message: message,
      mcoImage: mcoImage,
      meshSeqs: meshSeqs,
      resolvedProse: resolvedProse,
      playbackScope: playbackScope,
      isFromSelf: isFromSelf,
      showSenderName: showSenderName,
      showAvatar: showAvatar,
      highContrast: colorSchemeContrast == .increased,
      formattedBodyText: formattedBodyText,
      visibleBody: visibleBody,
      onTranslationAction: onTranslationAction
    )
    .messageBubbleLongPressGesture(
      isPressing: $isLongPressing,
      trigger: $longPressTrigger,
      onFire: { onLongPress?(message) }
    )
    .messageBubbleLongPressEffect(isPressing: isLongPressing, trigger: longPressTrigger)
  }

  private func makeStatusIndicator() -> some View {
    StatusIndicator(
      message: message,
      isFromSelf: isFromSelf,
      statusText: message.localizedStatusText,
      accessibilityStatusLabel: message.accessibilityStatusLabel,
      onRetry: onRetry
    )
  }
}

// MARK: - Timestamp View

private struct TimestampView: View {
  let date: Date

  var body: some View {
    Text(date, format: .dateTime.month().day().hour().minute())
      .font(.caption2)
      .foregroundStyle(.secondary)
      .padding(.vertical, 8)
  }
}

// MARK: - Bubble Content

private struct BubbleContent: View {
  let message: RoomMessageDTO
  let mcoImage: MCOImageContent?
  let meshSeqs: [MeshSeqContent]
  let resolvedProse: String
  let playbackScope: MeshSeqPlaybackScope?
  let isFromSelf: Bool
  let showSenderName: Bool
  let showAvatar: Bool
  let highContrast: Bool
  let formattedBodyText: AttributedString
  let visibleBody: MessageVisibleBody
  var onTranslationAction: (() -> Void)?

  @Environment(\.appTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme

  private var bubbleBackground: Color {
    if isFromSelf {
      if message.status == .failed {
        return AppColors.Message.outgoingBubbleFailed(highContrast: highContrast)
      }
      return theme.accentColor // matches UnifiedMessageBubble.resolvedBubbleColor
    }
    return theme.incomingBubbleColor
  }

  private var textColor: Color {
    isFromSelf ? theme.outgoingTextColor : .primary
  }

  var body: some View {
    VStack(alignment: isFromSelf ? .trailing : .leading, spacing: 0) {
      if !isFromSelf, showSenderName {
        Text(message.authorDisplayName)
          .font(.footnote)
          .bold()
          .foregroundStyle(theme.identityColor(
            forName: message.authorDisplayName,
            colorScheme: colorScheme,
            contrast: highContrast ? .increased : .standard
          ))
          .senderNamePlacement()
          .padding(.leading, IncomingBubbleAvatarMetrics.columnWidth)
          .accessibilityHidden(true)
      }

      IncomingAvatarGutter(
        identity: showAvatar ? .initials(name: message.authorDisplayName) : nil,
        reserveColumn: !isFromSelf,
        messageID: message.id
      ) {
        messageBox
      }
    }
  }

  private var messageBox: some View {
    VStack(alignment: isFromSelf ? .trailing : .leading, spacing: 2) {
      if let chrome = visibleBody.translation {
        BubbleTranslationControl(
          phase: chrome.phase,
          onTap: { onTranslationAction?() }
        )
      }
      messageBody
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(bubbleBackground)
    .clipShape(.rect(cornerRadius: BubbleFragmentStack.cornerRadius, style: .continuous))
    .overlay {
      BubbleSearchFocusOverlay(messageID: message.id, cornerRadius: BubbleFragmentStack.cornerRadius)
    }
  }

  @ViewBuilder
  private var messageBody: some View {
    if let mcoImage {
      MCOImageView(content: mcoImage)
    } else if !meshSeqs.isEmpty {
      VStack(alignment: isFromSelf ? .trailing : .leading, spacing: 6) {
        if !resolvedProse.isEmpty || visibleBody.plainText != nil {
          HighlightedMessageText(
            messageID: message.id,
            attributed: formattedBodyText,
            plainText: visibleBody.plainText,
            rawFallback: resolvedProse,
            baseColor: textColor,
            isOutgoing: isFromSelf
          )
        }
        if let playbackScope {
          ForEach(Array(meshSeqs.enumerated()), id: \.offset) { index, sequence in
            MeshSeqBubbleView(
              content: sequence,
              target: .message(id: message.id, index: index, scope: playbackScope),
              isFromSelf: isFromSelf
            )
          }
        }
      }
    } else {
      HighlightedMessageText(
        messageID: message.id,
        attributed: formattedBodyText,
        plainText: visibleBody.plainText,
        rawFallback: resolvedProse,
        baseColor: textColor,
        isOutgoing: isFromSelf
      )
    }
  }
}

// MARK: - Status Indicator

private struct StatusIndicator: View {
  let message: RoomMessageDTO
  let isFromSelf: Bool
  let statusText: String
  let accessibilityStatusLabel: String
  let onRetry: (() -> Void)?

  var body: some View {
    if isFromSelf {
      HStack(spacing: 4) {
        if message.status == .failed, let onRetry {
          Button {
            onRetry()
          } label: {
            HStack(spacing: 2) {
              Image(systemName: "arrow.clockwise")
              Text(L10n.Chats.Chats.Message.Status.retry)
            }
            .font(.caption2)
            .foregroundStyle(.blue)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.Chats.Chats.Message.Status.retry)
          .accessibilityHint(L10n.RemoteNodes.RemoteNodes.Room.Message.retryHint)
        }

        Text(statusText)
          .font(.caption2)
          .foregroundStyle(.secondary)

        if message.status == .failed {
          Image(systemName: "exclamationmark.circle")
            .font(.caption2)
            .foregroundStyle(.red)
        }
      }
      .padding(.trailing, 4)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(accessibilityStatusLabel)
    }
  }
}

#Preview("Self Message") {
  RoomMessageBubble(
    message: RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data(repeating: 0x42, count: 4),
      authorName: "Me",
      text: "Hello from me!",
      timestamp: UInt32(Date().timeIntervalSince1970),
      isFromSelf: true
    ),
    showTimestamp: true,
    showSenderName: false,
    showAvatar: false
  )
}

#Preview("Other Message") {
  RoomMessageBubble(
    message: RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data(repeating: 0x55, count: 4),
      authorName: "Alice",
      text: "Hello from Alice!",
      timestamp: UInt32(Date().timeIntervalSince1970),
      isFromSelf: false
    ),
    showTimestamp: true,
    showSenderName: true,
    showAvatar: true
  )
}

#Preview("Pending Message") {
  RoomMessageBubble(
    message: RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data(repeating: 0x42, count: 4),
      authorName: "Me",
      text: "Sending...",
      timestamp: UInt32(Date().timeIntervalSince1970),
      isFromSelf: true,
      status: .pending
    ),
    showTimestamp: true,
    showSenderName: false,
    showAvatar: false
  )
}

#Preview("Failed Message") {
  RoomMessageBubble(
    message: RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data(repeating: 0x42, count: 4),
      authorName: "Me",
      text: "This failed to send",
      timestamp: UInt32(Date().timeIntervalSince1970),
      isFromSelf: true,
      status: .failed
    ),
    showTimestamp: true,
    showSenderName: false,
    showAvatar: false,
    onRetry: {}
  )
}
