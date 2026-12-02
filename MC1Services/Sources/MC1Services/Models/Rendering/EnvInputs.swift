import Foundation

/// Environment-derived inputs that influence `MessageItem` content, from
/// `@AppStorage`, contrast, and the parent view's `deviceName`.
public struct EnvInputs: Sendable, Hashable {
  public let autoPlayGIFs: Bool
  public let showIncomingPath: Bool
  public let showIncomingHopCount: Bool
  public let showIncomingRegion: Bool
  public let showIncomingHeardCount: Bool
  public let showIncomingSendTime: Bool
  public let previewsEnabled: Bool
  public let isHighContrast: Bool
  /// App chrome darkness. Identity colors bake from this.
  public let isDark: Bool
  /// Map thumbnail darkness. Independent of `isDark`.
  public let mapBasemapIsDark: Bool
  /// User-controlled privacy gate. When false, `MessageFragmentBuilder` skips
  /// the map-preview fragment entirely so `MapPreviewFragmentView.onAppear`
  /// never fires the third-party tile request — the coordinate text in the
  /// message body remains tappable.
  public let showMapPreviews: Bool
  /// True when `OfflineMapService.isNetworkAvailable` is false. Sourced in
  /// `ChatConversationView` and threaded through `MapSnapshotRequest` so the
  /// snapshotter routes to the offline-pack style URL and the cache key for
  /// online and offline renders does not collide.
  public let isOffline: Bool
  public let currentUserName: String
  /// Active theme identifier (`Theme.id`). A `Sendable, Hashable` token — never a SwiftUI
  /// `Color`, which would pull SwiftUI into MC1Services and break `Hashable`. The MC1 side
  /// resolves it back to a `Theme` to bake outgoing-text/hashtag colors into `MessageTextPayload`.
  public let themeID: String
  /// App-locale language code (`"en"`, `"de"`, `"zh"`), never a region qualifier.
  /// A change forces a full `buildItems()` so Translation chrome re-evaluates.
  public let preferredLanguageCode: String
  /// User toggle for in-bubble Translate offers. When false, the bake skips
  /// language detection and builds no Translation chrome.
  public let translationOffersEnabled: Bool

  /// Dynamic Type size fingerprint. A `Sendable, Hashable` token (a `DynamicTypeSize` case
  /// name string supplied by the MC1 side, never the SwiftUI type itself) so a Dynamic Type
  /// change bumps the `EnvInputs` equality fingerprint like `themeID` and `isHighContrast` do,
  /// forcing a full `buildItems()` rebuild. It does not key the bubble text view's size cache:
  /// that cache is keyed on the `dynamicTypeSize` the renderer reads directly from its own
  /// `@Environment`. Reflow of already-visible cells is driven by the appearance reconfigure path.
  public let contentSizeCategory: String

  public init(
    autoPlayGIFs: Bool,
    showIncomingPath: Bool,
    showIncomingHopCount: Bool,
    showIncomingRegion: Bool,
    showIncomingHeardCount: Bool,
    showIncomingSendTime: Bool,
    previewsEnabled: Bool,
    isHighContrast: Bool,
    isDark: Bool,
    mapBasemapIsDark: Bool,
    showMapPreviews: Bool,
    isOffline: Bool,
    currentUserName: String,
    themeID: String,
    contentSizeCategory: String,
    preferredLanguageCode: String,
    translationOffersEnabled: Bool = AppStorageKey.defaultTranslationOffersEnabled
  ) {
    self.autoPlayGIFs = autoPlayGIFs
    self.showIncomingPath = showIncomingPath
    self.showIncomingHopCount = showIncomingHopCount
    self.showIncomingRegion = showIncomingRegion
    self.showIncomingHeardCount = showIncomingHeardCount
    self.showIncomingSendTime = showIncomingSendTime
    self.previewsEnabled = previewsEnabled
    self.isHighContrast = isHighContrast
    self.isDark = isDark
    self.mapBasemapIsDark = mapBasemapIsDark
    self.showMapPreviews = showMapPreviews
    self.isOffline = isOffline
    self.currentUserName = currentUserName
    self.themeID = themeID
    self.contentSizeCategory = contentSizeCategory
    self.preferredLanguageCode = preferredLanguageCode
    self.translationOffersEnabled = translationOffersEnabled
  }

  /// Identifier of the built-in default theme. Shared so `EnvInputs.default` and `Theme.default.id`
  /// (defined in the MC1 layer, which cannot see `Theme` from here) cannot drift apart.
  public static let defaultThemeID = "default"

  /// The system's unscaled Dynamic Type baseline (`DynamicTypeSize.large`). Shared so
  /// `EnvInputs.default` and the MC1-side token mapper agree on the baseline string and
  /// cannot drift apart.
  public static let defaultContentSizeCategory = "large"

  /// Fallback language code when `Locale.Language.languageCode` is missing.
  public static let defaultPreferredLanguageCode = "en"

  /// App-locale language subtag used as the Translation target (`en-US` → `en`).
  public static func preferredLanguageCode(from locale: Locale) -> String {
    locale.language.languageCode?.identifier ?? defaultPreferredLanguageCode
  }

  public static let `default` = EnvInputs(
    autoPlayGIFs: AppStorageKey.defaultAutoPlayGIFs,
    showIncomingPath: AppStorageKey.defaultShowIncomingPath,
    showIncomingHopCount: AppStorageKey.defaultShowIncomingHopCount,
    showIncomingRegion: AppStorageKey.defaultShowIncomingRegion,
    showIncomingHeardCount: AppStorageKey.defaultShowIncomingHeardCount,
    showIncomingSendTime: AppStorageKey.defaultShowIncomingSendTime,
    previewsEnabled: AppStorageKey.defaultLinkPreviewsEnabled,
    isHighContrast: false,
    isDark: false,
    mapBasemapIsDark: false,
    showMapPreviews: AppStorageKey.defaultShowMapPreviewThumbnails,
    isOffline: false,
    currentUserName: "",
    themeID: defaultThemeID,
    contentSizeCategory: defaultContentSizeCategory,
    preferredLanguageCode: defaultPreferredLanguageCode
  )

  public func textFormattingChangedFrom(_ other: EnvInputs) -> Bool {
    themeID != other.themeID
      || isDark != other.isDark
      || isHighContrast != other.isHighContrast
      || currentUserName != other.currentUserName
  }

  public func differsOnlyInMapAppearanceOrOffline(from other: EnvInputs) -> Bool {
    EnvInputs(
      autoPlayGIFs: autoPlayGIFs,
      showIncomingPath: showIncomingPath,
      showIncomingHopCount: showIncomingHopCount,
      showIncomingRegion: showIncomingRegion,
      showIncomingHeardCount: showIncomingHeardCount,
      showIncomingSendTime: showIncomingSendTime,
      previewsEnabled: previewsEnabled,
      isHighContrast: isHighContrast,
      isDark: isDark,
      mapBasemapIsDark: other.mapBasemapIsDark,
      showMapPreviews: showMapPreviews,
      isOffline: other.isOffline,
      currentUserName: currentUserName,
      themeID: themeID,
      contentSizeCategory: contentSizeCategory,
      preferredLanguageCode: preferredLanguageCode,
      translationOffersEnabled: translationOffersEnabled
    ) == other
  }
}
