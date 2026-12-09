import MC1Services
import SwiftUI

/// Two-layer drop shadow shown only while the bubble is lifted: a tight contact
/// shadow under the bubble plus a softer ambient one for depth.
private let liftContactShadowOpacity: Double = 0.10
private let liftContactShadowRadius: CGFloat = 3
private let liftContactShadowYOffset: CGFloat = 1
private let liftAmbientShadowOpacity: Double = 0.20
private let liftAmbientShadowRadius: CGFloat = 12
private let liftAmbientShadowYOffset: CGFloat = 4

/// Minimum width reserved on the edge opposite a bubble, so a message never
/// spans the full row width and its alignment stays legible.
private let bubbleRowOppositeEdgeMinInset: CGFloat = 40

/// Spacing between the bubble and its sibling fragments: reactions, link and
/// map previews. It also separates the sender name from the bubble, which is
/// why `senderNamePlacement` subtracts it from the name's own gap.
private let bubbleStackSpacing: CGFloat = 2

/// Top padding for same-cluster follow-ups (no direction switch, no new sender).
private let sameClusterPaddingTop: CGFloat = 2

/// Unified message bubble for both direct and channel messages.
///
/// Conforms to `Equatable` with comparison on `item` alone. Closures
/// (`imageResolver`, `callbacks`) and constant chrome (`contactName`,
/// `deviceName`, `configuration`) are intentionally excluded; every
/// render-affecting input is encoded into `MessageItem` during
/// `rebuildDisplayItem`.
struct UnifiedMessageBubble: View, Equatable {
  let message: MessageDTO
  let contactName: String
  let deviceName: String
  let configuration: MessageBubbleConfiguration
  let item: MessageItem
  /// Box-vs-sibling partition derived once in `MessageBubbleView.body`.
  /// Excluded from `==` (which stays `item`-only): it is a pure function of
  /// `item.content`, so equal items yield equal layouts.
  let layout: FragmentLayout
  let imageResolver: (ImageReference) -> UIImage?
  let callbacks: MessageBubbleCallbacks
  let playbackScope: MeshSeqPlaybackScope?

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.openURL) private var openURL
  @Environment(\.appTheme) private var theme

  private struct ReactionDetailsRequest: Identifiable {
    var id: UUID {
      messageID
    }

    let messageID: UUID
    let initialEmoji: String?
  }

  @State private var reactionDetails: ReactionDetailsRequest?
  @State private var isLongPressing = false
  @State private var longPressTrigger = 0

  nonisolated static func == (lhs: UnifiedMessageBubble, rhs: UnifiedMessageBubble) -> Bool {
    lhs.item == rhs.item
  }

  init(
    message: MessageDTO,
    contactName: String,
    deviceName: String = "Me",
    configuration: MessageBubbleConfiguration,
    item: MessageItem,
    layout: FragmentLayout,
    playbackScope: MeshSeqPlaybackScope? = nil,
    imageResolver: @escaping (ImageReference) -> UIImage? = { _ in nil },
    callbacks: MessageBubbleCallbacks = .init()
  ) {
    self.message = message
    self.contactName = contactName
    self.deviceName = deviceName
    self.configuration = configuration
    self.item = item
    self.layout = layout
    self.playbackScope = playbackScope
    self.imageResolver = imageResolver
    self.callbacks = callbacks
  }

  var body: some View {
    VStack(spacing: 0) {
      if item.grouping.showNewMessagesDivider {
        NewMessagesDividerView()
          .padding(.bottom, 4)
      }

      if item.grouping.showDayDivider {
        MessageDayDividerView(date: item.envelope.date)
      }

      HStack(alignment: .bottom, spacing: 4) {
        if item.envelope.isOutgoing {
          Spacer(minLength: bubbleRowOppositeEdgeMinInset)
        }

        VStack(alignment: item.envelope.isOutgoing ? .trailing : .leading, spacing: bubbleStackSpacing) {
          if !item.envelope.isOutgoing,
             configuration.showSenderName,
             item.grouping.showSenderName {
            SenderNameLabel(resolution: item.envelope.senderResolution, nameColor: senderColor)
              .senderNamePlacement(enclosingStackSpacing: bubbleStackSpacing)
              .padding(.leading, reserveAvatarColumn ? IncomingBubbleAvatarMetrics.columnWidth : 0)
          }

          bubbleActionsLongPress(bubbleWithOptionalAvatar)

          ForEach(Array(layout.siblings.enumerated()), id: \.offset) { _, fragment in
            siblingFragmentView(fragment)
              .padding(.leading, reserveAvatarColumn ? IncomingBubbleAvatarMetrics.columnWidth : 0)
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityMessageLabel)
        .accessibilityAction {
          callbacks.onLongPress?()
        }
        .accessibilityActions {
          if let chrome = layout.textPayload?.translation {
            switch chrome.phase {
            case .offer:
              Button(L10n.Chats.Chats.Message.Action.translate) {
                callbacks.onTranslationAction?()
              }
            case .showing:
              Button(L10n.Chats.Chats.Message.Action.showOriginal) {
                callbacks.onTranslationAction?()
              }
            case .inProgress:
              EmptyView()
            }
          }
          if item.footer.showStatusRow,
             item.footer.status == .failed,
             let onRetry = callbacks.onRetry {
            Button(L10n.Chats.Chats.Message.Action.retry) { onRetry() }
          }
          if hasReactionSummary {
            Button(L10n.Chats.Chats.Message.Action.viewReactions) {
              reactionDetails = ReactionDetailsRequest(messageID: message.id, initialEmoji: nil)
            }
          }
          ForEach(MessageLinkAccessibility.actions(
            previewURL: linkPreviewURL,
            formatted: layout.textPayload?.formatted
          )) { action in
            Button(action.name) { openURL(action.url) }
          }
          if let inline = inlineImage {
            switch inline.state {
            case .loaded:
              if let onImageTap = callbacks.onImageTap {
                Button(L10n.Chats.Chats.Message.Action.viewImage) { onImageTap() }
              }
            case .failed:
              if let onRetryInlineImage = callbacks.onRetryInlineImage {
                Button(L10n.Chats.Chats.Message.Action.retryImage) { onRetryInlineImage() }
              }
            case .disabled:
              if let onManualPreviewFetch = callbacks.onManualPreviewFetch {
                Button(L10n.Chats.Chats.Preview.tapToLoad) { onManualPreviewFetch() }
              }
            case .loading, .idle:
              EmptyView()
            }
          }
          ForEach(layout.meshSeqs) { entry in
            if case let .sequence(summary) = entry.content, summary.isPlayable {
              Button(L10n.Chats.Chats.Meshseq.togglePlayback) {
                callbacks.onToggleMeshSeqPlayback?(entry.index, summary.canonicalText, summary.loopByDefault)
              }
              Button(L10n.Chats.Chats.Meshseq.toggleLoop) {
                callbacks.onToggleMeshSeqLoop?(entry.index, summary.canonicalText, summary.loopByDefault)
              }
            }
          }
        }
        .accessibilityIdentifier(ChatScrollConstants.messageAccessibilityIdentifier(message.id))
        .messageBubbleLongPressEffect(isPressing: isLongPressing, trigger: longPressTrigger)

        if !item.envelope.isOutgoing {
          Spacer(minLength: bubbleRowOppositeEdgeMinInset)
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, paddingTop)
    .padding(.bottom, 0)
    // Keyed on `previewFetchTaskID` rather than `.onAppear`: the URL that
    // satisfies the fetch precondition is detected asynchronously and lands
    // as a reconfigure after the cell has already appeared, so a one-shot
    // appear trigger never starts the fetch. The id is message-scoped so
    // cell reuse can't drop the trigger.
    .task(id: item.previewFetchTaskID) {
      if item.shouldRequestPreviewFetch {
        callbacks.onRequestPreviewFetch?()
      }
    }
    .sheet(item: $reactionDetails) { request in
      ReactionDetailsSheet(messageID: request.messageID, initialEmoji: request.initialEmoji)
    }
  }

  /// Applies the bubble's actions-sheet long-press: a sustained press fires `onLongPress`, drives
  /// the lift, and bumps the haptic trigger. Shared by the box and the content-card siblings so a
  /// press anywhere on the bubble opens the same sheet.
  private func bubbleActionsLongPress(_ content: some View) -> some View {
    content.messageBubbleLongPressGesture(
      isPressing: $isLongPressing,
      trigger: $longPressTrigger,
      onFire: { callbacks.onLongPress?() }
    )
  }

  /// Sibling fragment: content cards keep the actions long-press; reactions open details on tap.
  /// Text and inline-image stay in `BubbleFragmentStack`; their switch arm is exhaustive-only.
  @ViewBuilder
  private func siblingFragmentView(_ fragment: MessageFragment) -> some View {
    let content = siblingFragmentBody(fragment)
    if Self.siblingWantsActionsLongPress(fragment) {
      bubbleActionsLongPress(content)
    } else {
      content
    }
  }

  @ViewBuilder
  private func siblingFragmentBody(_ fragment: MessageFragment) -> some View {
    switch fragment {
    case let .reactionSummary(summary):
      ReactionsFragmentView(
        summary: summary,
        onSelect: { emoji in
          reactionDetails = ReactionDetailsRequest(messageID: message.id, initialEmoji: emoji)
        }
      )
    case let .malwareWarning(url):
      MalwareWarningCard(url: url)
    case let .linkPreview(state):
      LinkPreviewFragmentView(
        state: state,
        imageResolver: imageResolver,
        onManualPreviewFetch: callbacks.onManualPreviewFetch
      )
    case let .mapPreview(state):
      MapPreviewFragmentView(
        state: state,
        snapshotResolver: { callbacks.snapshotResolver?($0) },
        onTap: { callbacks.onMapPreviewTap?($0) },
        onRequestSnapshot: { callbacks.requestSnapshot?($0) },
        onRetry: { callbacks.retrySnapshot?($0) }
      )
    case .text, .inlineImage, .mcoImage, .meshSeq:
      EmptyView()
    }
  }

  /// Content cards carry the actions-sheet long-press so a press on the card opens it.
  /// Reactions open details on tap; text and inline image already carry it on the box.
  static func siblingWantsActionsLongPress(_ fragment: MessageFragment) -> Bool {
    switch fragment {
    case .linkPreview, .mapPreview, .malwareWarning:
      true
    case .reactionSummary, .text, .inlineImage, .mcoImage, .meshSeq:
      false
    }
  }

  /// Channel incoming only. DM incoming and every outgoing row skip the column.
  private var reserveAvatarColumn: Bool {
    configuration.showsIncomingAvatars && !item.envelope.isOutgoing
  }

  private var showAvatar: Bool {
    reserveAvatarColumn && item.envelope.incomingAvatar != nil
  }

  private var bubbleWithOptionalAvatar: some View {
    IncomingAvatarGutter(
      identity: showAvatar ? item.envelope.incomingAvatar : nil,
      reserveColumn: reserveAvatarColumn,
      messageID: message.id
    ) {
      stackedBubble
    }
  }

  private var stackedBubble: some View {
    BubbleFragmentStack(
      item: item,
      layout: layout,
      bubbleColor: resolvedBubbleColor,
      timeColor: footerTimeColor,
      callbacks: callbacks,
      imageResolver: imageResolver,
      playbackScope: playbackScope
    )
    .shadow(
      color: Color.black.opacity(isLongPressing ? liftContactShadowOpacity : 0),
      radius: liftContactShadowRadius,
      x: 0,
      y: liftContactShadowYOffset
    )
    .shadow(
      color: Color.black.opacity(isLongPressing ? liftAmbientShadowOpacity : 0),
      radius: liftAmbientShadowRadius,
      x: 0,
      y: liftAmbientShadowYOffset
    )
  }

  // MARK: - Computed Properties

  private var resolvedBubbleColor: Color {
    if item.envelope.isOutgoing {
      if item.envelope.hasFailed {
        return AppColors.Message.outgoingBubbleFailed(
          highContrast: colorSchemeContrast == .increased
        )
      }
      return theme.accentColor
    }
    return theme.incomingBubbleColor
  }

  private var senderColor: Color {
    theme.identityColor(
      forName: item.envelope.senderName,
      colorScheme: colorScheme,
      contrast: colorSchemeContrast
    )
  }

  /// Color for the send time rendered inside the bubble. `.secondary` reads
  /// well on the gray incoming bubble; on the accent-colored outgoing bubble it
  /// would wash out, so use a translucent outgoing-text color instead.
  private var footerTimeColor: Color {
    item.envelope.isOutgoing ? theme.outgoingTextColor.opacity(0.7) : .secondary
  }

  private var paddingTop: CGFloat {
    // A direction switch (someone else replying) is the strongest visual
    // break, then a new named sender within a channel. Same-sender follow-ups
    // stay tightly stacked.
    if item.grouping.showDirectionGap { return 14 }
    if item.grouping.showSenderName { return 8 }
    return sameClusterPaddingTop
  }

  var accessibilityMessageLabel: String {
    var label = ""
    if !item.envelope.isOutgoing, configuration.showSenderName {
      let resolution = item.envelope.senderResolution
      if let nickname = resolution.unverifiedNickname {
        let rawName = L10n.Chats.Chats.Message.Sender.unverifiedNicknameFormat(item.envelope.senderName)
        label = "\(nickname) \(rawName): "
        label += "\(L10n.Chats.Chats.Message.Sender.unverifiedNicknameAccessibilityLabel), "
      } else {
        label = "\(item.envelope.senderName): "
        if resolution.isFallback {
          label += "\(L10n.Chats.Chats.Message.Sender.possibleMatch), "
        }
      }
    }
    if let imageLabel = layout.mcoImage?.accessibilityLabel {
      label += imageLabel
    } else if !layout.meshSeqs.isEmpty {
      var parts: [String] = []
      if let textPayload = layout.textPayload {
        let prose = MessageVisibleBody(
          stored: textPayload.raw,
          translation: textPayload.translation
        ).spokenText
        if !prose.isEmpty {
          parts.append(prose)
        }
      }
      parts.append(contentsOf: layout.meshSeqs.map(\.content.accessibilityLabel))
      label += parts.joined(separator: ", ")
    } else {
      label += MessageVisibleBody(
        stored: message.text,
        translation: layout.textPayload?.translation
      ).spokenText
    }
    if item.envelope.isOutgoing {
      label += ", \(MessageStatusText.text(for: item.footer))"
    }
    if !item.envelope.isOutgoing {
      if item.footer.showHop {
        label += ", \(L10n.Chats.Chats.Message.HopCount.accessibilityLabel(item.footer.hopCount))"
      }
      if let formattedPath = item.footer.formattedPath {
        label += ", \(L10n.Chats.Chats.Message.Path.accessibilityLabel(formattedPath))"
      }
      if let region = item.footer.regionToShow {
        label += ", \(MessageRegionAccessibility.label(regionName: region, matchNames: item.footer.regionMatchNames))"
      }
    }
    return label
  }
}

private extension UnifiedMessageBubble {
  var inlineImage: InlineImage? {
    layout.inlineImage
  }

  var hasReactionSummary: Bool {
    layout.siblings.contains { if case .reactionSummary = $0 { true } else { false } }
  }

  var linkPreviewURL: URL? {
    for fragment in layout.siblings {
      if case let .linkPreview(state) = fragment {
        return state.primaryURL
      }
    }
    return nil
  }
}
