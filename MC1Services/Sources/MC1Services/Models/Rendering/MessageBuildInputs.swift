import Foundation

/// Per-message build inputs. `Sendable`, value-typed snapshot the builder
/// consumes. The view model constructs one per message at build time from
/// its current properties. `imageRefs` carry handles, not UIImages —
/// UIImage resolution happens at render time via the bubble's
/// `imageResolver` callback (UIImage is not Sendable). Env-derived flags
/// live on `EnvInputs`, the builder's second parcel.
public struct MessageBuildInputs: Sendable, Hashable {
  public let messageID: UUID
  public let previewState: PreviewLoadState
  public let loadedPreview: LinkPreviewDataDTO?
  public let cachedURL: URL?
  /// Whether `cachedURL` should route to the inline-image fragment. The
  /// extension-based classification minus any URL the view model has since
  /// discovered serves an HTML page (and so must reroute to link preview).
  /// Precomputed at build time so the pure builder consumes one decision.
  public let isInlineImageURL: Bool
  public let hasInlineImageRef: Bool
  public let hasPreviewImageRef: Bool
  public let hasPreviewIconRef: Bool
  public let imageIsGIF: Bool
  /// Cached width-over-height ratio for `cachedURL` when it points to an
  /// inline image. Resolved at build time so the bubble can reserve the
  /// correct frame on first paint. `nil` for non-image URLs or when the
  /// dimensions store has not yet seen this URL.
  public let inlineImageAspect: Double?
  /// Remembered width-over-height ratio of the link-preview hero image for
  /// `cachedURL`, resolved at build time from the persisted dimensions store.
  /// Lets the loading shimmer reserve the final card footprint so the cell
  /// does not change height when the image arrives. `nil` when the URL's
  /// hero size has never been seen.
  public let previewHeroAspect: Double?
  /// Latitude of the first linkified coordinate in the message text, or nil.
  /// Drives the `.mapPreview` fragment. Stored as `Double` for `Hashable`.
  public let mapPreviewLatitude: Double?
  public let mapPreviewLongitude: Double?
  /// True once the snapshot for this coordinate's `(rounded lat/lon, isDark)`
  /// request has resolved (cached or failed). Build-time value: a
  /// `UIHostingConfiguration` cell only re-evaluates when its item changes.
  public let isMapPreviewReady: Bool
  public let formattedText: AttributedString?
  public let baseColor: BaseColorSlot
  public let formattedPath: String?
  public let senderResolution: NodeNameResolution
  public let showTimestamp: Bool
  public let showDirectionGap: Bool
  public let showSenderName: Bool
  public let showNewMessagesDivider: Bool
  /// True for the first message of a new calendar day; drives the day separator.
  public let showDayDivider: Bool
  /// Present only on channel incoming cluster-end rows. Never a JPEG.
  public let incomingAvatar: IncomingAvatarIdentity?
  /// Already-decided Translation chrome. The builder copies this onto the
  /// text payload and never calls the detector.
  public let translation: MessageTranslationChrome?
  /// Pre-parsed MeshSeq tokens and stripped prose text from bake state, if
  /// the message contains `sq1:` tokens.
  public let parsedMeshSeq: ParsedMeshSeqMessage?

  public init(
    messageID: UUID,
    previewState: PreviewLoadState,
    loadedPreview: LinkPreviewDataDTO?,
    cachedURL: URL?,
    isInlineImageURL: Bool,
    hasInlineImageRef: Bool,
    hasPreviewImageRef: Bool,
    hasPreviewIconRef: Bool,
    imageIsGIF: Bool,
    inlineImageAspect: Double? = nil,
    previewHeroAspect: Double? = nil,
    mapPreviewLatitude: Double? = nil,
    mapPreviewLongitude: Double? = nil,
    isMapPreviewReady: Bool = false,
    formattedText: AttributedString?,
    baseColor: BaseColorSlot,
    formattedPath: String?,
    senderResolution: NodeNameResolution,
    showTimestamp: Bool,
    showDirectionGap: Bool,
    showSenderName: Bool,
    showNewMessagesDivider: Bool,
    showDayDivider: Bool = false,
    incomingAvatar: IncomingAvatarIdentity? = nil,
    translation: MessageTranslationChrome? = nil,
    parsedMeshSeq: ParsedMeshSeqMessage? = nil
  ) {
    self.messageID = messageID
    self.previewState = previewState
    self.loadedPreview = loadedPreview
    self.cachedURL = cachedURL
    self.isInlineImageURL = isInlineImageURL
    self.hasInlineImageRef = hasInlineImageRef
    self.hasPreviewImageRef = hasPreviewImageRef
    self.hasPreviewIconRef = hasPreviewIconRef
    self.imageIsGIF = imageIsGIF
    self.inlineImageAspect = inlineImageAspect
    self.previewHeroAspect = previewHeroAspect
    self.mapPreviewLatitude = mapPreviewLatitude
    self.mapPreviewLongitude = mapPreviewLongitude
    self.isMapPreviewReady = isMapPreviewReady
    self.formattedText = formattedText
    self.baseColor = baseColor
    self.formattedPath = formattedPath
    self.senderResolution = senderResolution
    self.showTimestamp = showTimestamp
    self.showDirectionGap = showDirectionGap
    self.showSenderName = showSenderName
    self.showNewMessagesDivider = showNewMessagesDivider
    self.showDayDivider = showDayDivider
    self.incomingAvatar = incomingAvatar
    self.translation = translation
    self.parsedMeshSeq = parsedMeshSeq
  }
}
