import Foundation

/// Typed wrapper for `@AppStorage` / `UserDefaults` key strings: user
/// preferences and lightweight UI state in `UserDefaults.standard`.
/// Connection-infrastructure keys (reverse-DNS `com.pocketmesh.*`) and the
/// theme keys live in `PersistenceKeys`; the two namespaces never share a key.
///
/// Raw values are pinned to the exact on-disk key each callsite previously
/// used as a literal, so a case rename can't silently mint a new key and
/// orphan existing user data. Keep them pinned when adding cases.
///
/// A key added here does not survive backup/restore automatically: register
/// it in `BackupUserDefaults` (a mapping row or a special-cased branch)
/// unless the value is intentionally device-local.
public enum AppStorageKey: String {
  case hasCompletedOnboarding
  case liveActivityEnabled
  case showIncomingPath
  case showIncomingHopCount
  case showIncomingRegion
  case showIncomingHeardCount
  case showIncomingSendTime
  case linkPreviewsEnabled
  case linkPreviewsAutoResolveDM
  case linkPreviewsAutoResolveChannels
  /// Retained for the backup wire format only; the `linkPreviewsEnabled` master
  /// now gates inline images, so this value is round-tripped but never read.
  case showInlineImages
  case autoPlayGIFs
  case replyWithQuote
  case showMapPreviewThumbnails
  case nodesSortOrder
  case discoverySortOrder
  case tracePathViewMode
  case mapStyleSelection
  case mapShowLabels
  case mapClusteringEnabled
  case mapNorthLocked
  case showDiscoveredNodesOnMap
  /// Per-host map filter JSON (`MapFilterState.storageString`).
  /// Raw values match `BackupUserDefaults` property names so coverage tests stay aligned.
  case mapFilterMainMap
  case mapFilterTracePath
  case mapFilterNeighborSNR
  /// RX Log filter JSON (`RxLogFilter.storageString`). Raw value matches the
  /// `BackupUserDefaults` property name.
  case rxLogFilter
  case mapColorSchemePreference
  case hasSeenRepeaterDragHint
  /// In-bubble Translate target. `"app"` follows the app locale; `"overlay"` is
  /// the system Translate sheet; any other value is a language subtag (`da`, `zh`).
  case translationTargetLanguage
  /// When true, tap-Translate opens the system Translate sheet. Separate from
  /// `translationTargetLanguage` so the language subtag is not overwritten.
  case useDefaultTranslationApp
  /// When false, incoming messages skip language detection and show no
  /// in-bubble Translate button.
  case translationOffersEnabled
  case autoDeleteStaleNodesDays
  /// Initial attempts use the contact's current out path, which can be Flood.
  case dmDirectAttempts
  /// Zero disables the out path reset and fallback sends.
  case dmFloodAttempts
  /// Off keeps the known route after a timeout. A missing key means on.
  case remoteFloodFallback
  case lastStaleCleanupDate
  case frequentEmojis
  case recentReactionEmojis
  case quickRepliesPreferences
  case isDemoModeUnlocked
  case isDemoModeEnabled
  /// Intentionally device-local: not registered in BackupUserDefaults so restored
  /// hardware still shows the current release's notes once. Registering it would
  /// suppress the sheet on a genuinely new device.
  case lastShownWhatsNewVersion
  /// Left out of `BackupUserDefaults`, so a restored on value cannot enable collection. A missing key stays off.
  case collectDebugLogs
  /// Intentionally device-local: a display preference for the Pixel Paint canvas, not registered in `BackupUserDefaults`.
  case pixelPaintShowsGrid
  /// Intentionally device-local: tracks whether this device completed a tip so Settings can
  /// soften its support subtitle without altering the backup wire format.
  case hasTipped
  /// Intentionally device-local: left out of BackupUserDefaults so restoring an older
  /// backup cannot automatically delete historical messages on another device.
  case messageRetentionDays

  // Notification toggles read by NotificationPreferences and
  // NotificationPreferencesStore; all share defaultNotificationEnabled.
  case notifyContactMessages
  case notifyChannelMessages
  case notifyRoomMessages
  case notifyNewContacts
  case notifyNewContactsContact
  case notifyNewContactsRepeater
  case notifyNewContactsRoom
  case notifyReactions
  case notificationSoundEnabled
  case notificationBadgeEnabled
  case notifyLowBattery

  public static let defaultShowIncomingPath: Bool = false
  public static let defaultShowIncomingHopCount: Bool = false
  public static let defaultShowIncomingRegion: Bool = false
  public static let defaultShowIncomingHeardCount: Bool = false
  public static let defaultShowIncomingSendTime: Bool = false
  public static let defaultLinkPreviewsEnabled: Bool = false
  public static let defaultLinkPreviewsAutoResolveDM: Bool = true
  public static let defaultLinkPreviewsAutoResolveChannels: Bool = true
  public static let defaultAutoPlayGIFs: Bool = true
  public static let defaultReplyWithQuote: Bool = false
  public static let defaultShowMapPreviewThumbnails: Bool = true
  public static let defaultMapShowLabels: Bool = true
  public static let defaultMapClusteringEnabled: Bool = true
  public static let defaultMapNorthLocked: Bool = false
  public static let defaultShowDiscoveredNodesOnMap: Bool = false
  /// Raw value of `AppColorSchemePreference.system` — basemap only, not app chrome.
  public static let defaultMapColorSchemePreference: String = "system"
  public static let defaultHasSeenRepeaterDragHint: Bool = false
  /// Sentinel: in-bubble Translate follows the app locale.
  public static let defaultTranslationTargetLanguage: String = "app"
  public static let defaultUseDefaultTranslationApp: Bool = false
  public static let defaultTranslationOffersEnabled: Bool = true
  public static let defaultLiveActivityEnabled: Bool = true
  public static let defaultPixelPaintShowsGrid: Bool = true
  public static let defaultHasTipped: Bool = false
  /// Days before a non-favorite node is auto-deleted; 0 disables cleanup.
  public static let defaultAutoDeleteStaleNodesDays: Int = 0
  public static let defaultDMDirectAttempts: Int = DMSendBudget.defaultDirectAttempts
  public static let defaultDMFloodAttempts: Int = DMSendBudget.defaultFloodAttempts
  public static let defaultRemoteFloodFallback: Bool = RemoteFloodFallback.defaultEnabled
  /// `timeIntervalSinceReferenceDate` of the last cleanup; 0 means never ran.
  public static let defaultLastStaleCleanupDate: Double = 0
  /// Days to retain local messages; 0 means keep forever.
  public static let defaultMessageRetentionDays: Int = MessageRetentionPeriod.forever.rawValue
  /// Shared default for every notification toggle case.
  public static let defaultNotificationEnabled: Bool = true
}
