import Foundation

/// Builds the immutable `[MessageFragment]` for a message from a `Sendable`
/// `MessageBuildInputs` snapshot. Pure function — no I/O, no async, no actor
/// state, no side effects. Unit-tested in isolation.
public enum MessageFragmentBuilder {
  /// Sentinel URL used when an inline image fragment falls into a `.failed`
  /// state without a real source URL. `about:blank` is RFC-defined and parses
  /// reliably, so the force-unwrap is safe; the bubble renders this as the
  /// generic failure placeholder.
  private static let blankURL = URL(string: "about:blank")!

  public static func makeItem(
    for message: MessageDTO,
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) -> MessageItem {
    MessageItem(
      id: message.id,
      envelope: makeEnvelope(for: message, inputs: inputs),
      content: makeFragments(for: message, inputs: inputs, envInputs: envInputs),
      footer: makeFooter(for: message, inputs: inputs, envInputs: envInputs),
      grouping: makeGrouping(inputs: inputs),
      shouldRequestPreviewFetch: shouldRequestPreviewFetch(
        inputs: inputs,
        message: message
      )
    )
  }

  public static func makeFragments(
    for message: MessageDTO,
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) -> [MessageFragment] {
    var fragments: [MessageFragment] = []

    if let image = MCOImageCodec.content(from: message.text) {
      fragments.append(.mcoImage(image))
      if let summary = message.reactionSummary, !summary.isEmpty {
        fragments.append(.reactionSummary(summary))
      }
      return fragments
    }

    let parsedSequence = inputs.parsedMeshSeq ?? MeshSeqCodec.parsedSequenceMessage(from: message.text)
    if let parsedSequence {
      if !parsedSequence.isPureSequenceMessage {
        fragments.append(.text(makeText(
          raw: parsedSequence.proseText,
          message: message,
          inputs: inputs,
          envInputs: envInputs
        )))
      }
      for content in parsedSequence.contents {
        fragments.append(.meshSeq(content))
      }
      if let summary = message.reactionSummary, !summary.isEmpty {
        fragments.append(.reactionSummary(summary))
      }
      if parsedSequence.isPureSequenceMessage {
        return fragments
      }
    } else {
      fragments.append(.text(makeText(
        raw: message.text,
        message: message,
        inputs: inputs,
        envInputs: envInputs
      )))

      if let summary = message.reactionSummary, !summary.isEmpty {
        fragments.append(.reactionSummary(summary))
      }
    }

    let url = inputs.cachedURL
    let isImageURL = inputs.isInlineImageURL

    if inputs.previewState == .malwareWarning, let url {
      fragments.append(.malwareWarning(url))
      appendMapPreviewIfPresent(&fragments, inputs: inputs, envInputs: envInputs)
      return fragments
    }

    if envInputs.previewsEnabled {
      if isImageURL {
        fragments.append(.inlineImage(
          makeInlineImage(url: url, inputs: inputs, envInputs: envInputs)
        ))
      } else {
        fragments.append(.linkPreview(
          makeLinkPreview(message: message, url: url, inputs: inputs)
        ))
      }
    }

    appendMapPreviewIfPresent(&fragments, inputs: inputs, envInputs: envInputs)
    return fragments
  }

  /// Appends a `.mapPreview` for the first linkified coordinate, if any. Sibling
  /// order is deterministic (array order), so it sits after a link preview. The
  /// card is independent of any suspicious URL, so it is shown on malware
  /// messages too (the location is not the link).
  private static func appendMapPreviewIfPresent(
    _ fragments: inout [MessageFragment],
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) {
    // Privacy gate: when the user has disabled chat map thumbnails, skip the
    // fragment entirely so `MapPreviewFragmentView.onAppear` never fires the
    // third-party tile request. The coordinate text inside the message body
    // remains tappable through the formatted-text link path.
    guard envInputs.showMapPreviews else { return }
    guard let latitude = inputs.mapPreviewLatitude,
          let longitude = inputs.mapPreviewLongitude else { return }
    fragments.append(.mapPreview(MapPreviewFragmentState(
      latitude: latitude,
      longitude: longitude,
      isDark: envInputs.mapBasemapIsDark,
      isOffline: envInputs.isOffline,
      isReady: inputs.isMapPreviewReady
    )))
  }

  private static func makeText(
    raw: String,
    message: MessageDTO,
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) -> MessageTextPayload {
    MessageTextPayload(
      raw: raw,
      formatted: inputs.formattedText,
      baseColor: inputs.baseColor,
      isOutgoing: message.isOutgoing,
      currentUserName: envInputs.currentUserName,
      translation: inputs.translation
    )
  }

  private static func makeInlineImage(
    url: URL?,
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) -> InlineImage {
    let loadState: InlineImage.LoadState = switch inputs.previewState {
    case .loaded:
      if inputs.hasInlineImageRef {
        .loaded(
          ImageReference(
            cacheKey: inputs.messageID,
            role: .inline,
            url: url.map { ImageURLClassifier.directImageURL(for: $0) }
          ),
          isGIF: inputs.imageIsGIF
        )
      } else if let url {
        .loading(url)
      } else {
        .failed(Self.blankURL)
      }
    case .loading:
      url.map { .loading($0) } ?? .failed(Self.blankURL)
    case .noPreview:
      url.map { .failed($0) } ?? .failed(Self.blankURL)
    case .disabled:
      url.map { .disabled($0) } ?? .failed(Self.blankURL)
    case .idle, .malwareWarning:
      url.map { .idle($0) } ?? .failed(Self.blankURL)
    }
    return InlineImage(
      state: loadState,
      autoPlayGIFs: envInputs.autoPlayGIFs,
      cachedAspect: inputs.inlineImageAspect
    )
  }

  private static func makeLinkPreview(
    message: MessageDTO,
    url: URL?,
    inputs: MessageBuildInputs
  ) -> LinkPreviewFragmentState {
    let previewCacheURL = inputs.loadedPreview.flatMap { URL(string: $0.url) } ?? url
    let legacyImageRef = inputs.hasPreviewImageRef
      ? ImageReference(cacheKey: inputs.messageID, role: .linkPreviewImage)
      : nil
    let legacyIconRef = inputs.hasPreviewIconRef
      ? ImageReference(cacheKey: inputs.messageID, role: .linkPreviewIcon)
      : nil

    let mode: LinkPreviewFragmentState.Mode = switch inputs.previewState {
    case .loaded:
      if let preview = inputs.loadedPreview {
        .loaded(
          preview,
          image: inputs.hasPreviewImageRef
            ? ImageReference(cacheKey: inputs.messageID, role: .linkPreviewImage, url: previewCacheURL)
            : nil,
          icon: inputs.hasPreviewIconRef
            ? ImageReference(cacheKey: inputs.messageID, role: .linkPreviewIcon, url: previewCacheURL)
            : nil
        )
      } else {
        .noPreview
      }
    case .loading:
      url.map { .loading($0) } ?? .idle
    case .noPreview:
      .noPreview
    case .disabled:
      url.map { .disabled($0) } ?? .idle
    case .idle:
      if let urlString = message.linkPreviewURL,
         let legacyURL = URL(string: urlString) {
        .legacy(
          url: legacyURL,
          title: message.linkPreviewTitle,
          image: legacyImageRef,
          icon: legacyIconRef
        )
      } else if let url {
        .loading(url)
      } else {
        .idle
      }
    case .malwareWarning:
      .idle
    }
    return LinkPreviewFragmentState(mode: mode, heroAspectHint: inputs.previewHeroAspect)
  }

  private static func makeEnvelope(
    for message: MessageDTO,
    inputs: MessageBuildInputs
  ) -> MessageEnvelope {
    MessageEnvelope(
      messageID: message.id,
      isOutgoing: message.isOutgoing,
      senderName: inputs.senderResolution.displayName,
      senderResolution: inputs.senderResolution,
      status: message.status,
      // Send time, not drain time: the centered divider is the sole time surface,
      // so a days-old drained message must not be relabeled at its delivery time.
      date: message.senderDate,
      hasFailed: message.hasFailed,
      containsSelfMention: message.containsSelfMention,
      mentionSeen: message.mentionSeen,
      incomingAvatar: inputs.incomingAvatar
    )
  }

  private static func makeFooter(
    for message: MessageDTO,
    inputs: MessageBuildInputs,
    envInputs: EnvInputs
  ) -> MessageFooter {
    let showHop = envInputs.showIncomingHopCount && message.isFloodRouted && !message.isOutgoing
      && message.hopCount != nil
    let showHeardCount = envInputs.showIncomingHeardCount
      && !message.isOutgoing
      && message.heardRepeats > 0
    // Region chip: flood routes only, when the setting is on. Coalesce dual
    // fields; bake the slash join here so the scroll path does not re-filter.
    let regionToShow: String?
    let regionMatchNames: [String]
    if envInputs.showIncomingRegion, message.isFloodRouted {
      let resolved = RegionScopeSemantics.coalesce(
        scope: message.regionScope,
        matches: message.regionScopeMatches
      )
      regionToShow = RegionScopeSemantics.chipLabel(from: resolved)
      regionMatchNames = RegionScopeSemantics.matchNames(from: resolved)
    } else {
      regionToShow = nil
      regionMatchNames = []
    }
    // Send time shows inside every bubble — incoming and outgoing, DM and
    // channel. It is the sole time surface now that the centered cluster
    // marker is gone, so it is unconditional (no toggle, not gated on
    // `isFloodRouted`). Shows the clock-corrected `senderDate`, not the raw
    // wire value, so a skewed sender clock doesn't put a misleading timestamp
    // in the bubble; the badge flags the substitution and the raw value is
    // available in the message info sheet.
    let sendTimeToShow: Date? = message.senderDate
    return MessageFooter(
      showHop: showHop,
      hopCount: message.hopCount ?? 0,
      formattedPath: inputs.formattedPath,
      regionToShow: regionToShow,
      regionMatchNames: regionMatchNames,
      sendTimeToShow: sendTimeToShow,
      sendTimeWasCorrected: message.timestampCorrected && message.hasWireSendTime,
      showStatusRow: message.isOutgoing,
      status: message.status,
      isChannelMessage: message.isChannelMessage,
      heardRepeats: message.heardRepeats,
      showHeardCount: showHeardCount,
      retryAttempt: message.retryAttempt,
      maxRetryAttempts: message.maxRetryAttempts,
      sendCount: message.sendCount
    )
  }

  private static func makeGrouping(inputs: MessageBuildInputs) -> GroupingFlags {
    GroupingFlags(
      showTimestamp: inputs.showTimestamp,
      showDirectionGap: inputs.showDirectionGap,
      showSenderName: inputs.showSenderName,
      showNewMessagesDivider: inputs.showNewMessagesDivider,
      showDayDivider: inputs.showDayDivider
    )
  }

  /// Mirrors the predicate the bubble's `.onAppear` evaluated as
  /// `previewState == .idle && detectedURL != nil && message.linkPreviewURL == nil`.
  /// Pre-computed on the builder so the bubble body does not read view-model
  /// state during render.
  private static func shouldRequestPreviewFetch(
    inputs: MessageBuildInputs,
    message: MessageDTO
  ) -> Bool {
    guard inputs.cachedURL != nil,
          inputs.previewState == .idle,
          message.linkPreviewURL == nil,
          message.mcoImage == nil else {
      return false
    }
    let parsed = inputs.parsedMeshSeq ?? MeshSeqCodec.parsedSequenceMessage(from: message.text)
    return !(parsed?.isPureSequenceMessage ?? false)
  }
}
