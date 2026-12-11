import Foundation
import os
import UserNotifications

// MARK: - Notification Categories

/// Notification category identifiers
enum NotificationCategory: String {
  case directMessage = "DIRECT_MESSAGE"
  case channelMessage = "CHANNEL_MESSAGE"
  case roomMessage = "ROOM_MESSAGE"
  case reaction = "REACTION"
  case lowBattery = "LOW_BATTERY"
}

/// Notification action identifiers
enum NotificationAction: String {
  case reply = "REPLY_ACTION"
  case markRead = "MARK_READ_ACTION"
  case dismiss = "DISMISS_ACTION"
}

// MARK: - Notification Service

/// Service for managing local notifications.
/// Handles message notifications, quick reply actions, and battery warnings.
@Observable
@MainActor
public final class NotificationService {
  // MARK: - Properties

  private let logger = Logger(subsystem: "com.mc1", category: "Notifications")
  @ObservationIgnored private let notificationDefaults: UserDefaults
  @ObservationIgnored private let systemOperations: SystemOperations

  /// Whether notification permissions are authorized
  public private(set) var isAuthorized: Bool = false

  /// Current authorization status
  public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

  /// Provider for localized notification strings
  private var stringProvider: NotificationStringProvider?

  /// Sets the string provider for localized notification content.
  /// - Parameter provider: The provider implementation from the app layer
  public func setStringProvider(_ provider: NotificationStringProvider) {
    stringProvider = provider
  }

  /// Read access for same-module collaborators (`NotificationActionHandler`)
  /// that build localized display strings.
  var strings: NotificationStringProvider? {
    stringProvider
  }

  /// Badge count
  public private(set) var badgeCount: Int = 0

  /// Whether message notifications are temporarily suppressed (during sync window)
  public var isSuppressingNotifications: Bool = false

  // MARK: - Active Conversation Tracking

  /// Currently active contact ID (user is viewing this chat)
  public var activeContactID: UUID?

  /// Currently active channel index (user is viewing this channel)
  public var activeChannelIndex: UInt8?

  /// Device ID for the active channel
  public var activeChannelRadioID: UUID?

  /// Currently active room session ID (user is viewing this room)
  public var activeRoomSessionID: UUID?

  /// Atomically sets the active conversation, clearing every slot the caller
  /// does not pass. Opening one conversation type therefore clears the other
  /// types in a single assignment, so a foreground banner is never suppressed
  /// for a conversation the user just left. Only one slot is ever populated
  /// because exactly one conversation detail is visible at a time.
  public func setActiveConversation(
    contactID: UUID? = nil,
    channelIndex: UInt8? = nil,
    channelRadioID: UUID? = nil,
    roomSessionID: UUID? = nil
  ) {
    activeContactID = contactID
    activeChannelIndex = channelIndex
    activeChannelRadioID = channelRadioID
    activeRoomSessionID = roomSessionID
  }

  // MARK: - Badge Management

  /// Callback to get total unread count from data layer
  /// Returns (contactUnread, channelUnread, roomUnread) tuple for preference-aware calculation
  /// Installed by `AppState.wireServicesIfConnected`.
  public var getBadgeCount: (@Sendable () async -> (contacts: Int, channels: Int, rooms: Int))?

  /// Cached notification preferences (refreshed on each badge update)
  private var cachedPreferences: NotificationPreferences?

  /// Last time preferences were refreshed
  private var preferencesLastRefreshed: Date = .distantPast

  /// Pending badge update task (for debouncing rapid updates)
  private var pendingBadgeUpdate: Task<Void, Never>?

  /// Stored draft messages for contacts (keyed by contactID string).
  /// Used when quick reply fails due to disconnection.
  ///
  /// - Important: Drafts are stored in-memory ONLY and will be LOST if:
  ///   - The app is force quit by the user
  ///   - The app is terminated by iOS due to memory pressure
  ///   - The device is restarted
  ///
  /// Drafts persist until consumed via `consumeDraft(for:)` or until the app
  /// terminates. If disk persistence is needed in the future, consider SwiftData
  /// storage with appropriate cleanup policies.
  @MainActor private var pendingDrafts: [String: String] = [:]

  // MARK: - Initialization

  public convenience init() {
    self.init(notificationDefaults: .standard, systemOperations: .live)
  }

  public init(notificationDefaults: UserDefaults, systemOperations: SystemOperations) {
    self.notificationDefaults = notificationDefaults
    self.systemOperations = systemOperations
  }

  /// Sets up notification categories and checks current authorization status.
  public func setup() async {
    Self.registerCategories(stringProvider: stringProvider)
    await checkAuthorizationStatus()
  }

  // MARK: - Authorization

  /// Requests notification authorization.
  @discardableResult
  public func requestAuthorization() async -> Bool {
    do {
      let options: UNAuthorizationOptions = [.alert, .sound, .badge]
      let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: options)
      isAuthorized = granted
      authorizationStatus = granted ? .authorized : .denied
      return granted
    } catch {
      isAuthorized = false
      authorizationStatus = .denied
      return false
    }
  }

  /// Checks current authorization status.
  public func checkAuthorizationStatus() async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    authorizationStatus = settings.authorizationStatus
    isAuthorized = settings.authorizationStatus == .authorized
  }

  // MARK: - Sending Notifications

  /// App `Chats` table entry that names an MCOimg, so a notification never shows Base91.
  private nonisolated static let mcoImageNameKey = "chats.mcoimg.image"
  private nonisolated static let mcoImageNameTable = "Chats"
  private nonisolated static let mcoImageNameFallback = "Pixel drawing"
  private nonisolated static let meshSeqNameKey = "chats.meshseq.sequence"
  private nonisolated static let meshSeqNameFallback = "Music sequence"

  /// Localized MCOimg name from the app bundle, or the English fallback when the table is absent.
  nonisolated static func mcoImageName(bundle: Bundle = .main) -> String {
    bundle.localizedString(forKey: mcoImageNameKey, value: mcoImageNameFallback, table: mcoImageNameTable)
  }

  nonisolated static func meshSeqName(bundle: Bundle = .main) -> String {
    bundle.localizedString(forKey: meshSeqNameKey, value: meshSeqNameFallback, table: mcoImageNameTable)
  }

  /// Space-joined MECP reading, then the sender prefix. Decode runs on `messageText`
  /// alone so a channel body is never parsed as `Ada: MECP/…`. An MCOimg reads as its name.
  nonisolated static func arrivalBody(
    messageText: String,
    senderName: String? = nil,
    bundle: Bundle = .main
  ) -> String {
    let body: String = if MCOImageCodec.isMCOImageText(messageText) {
      mcoImageName(bundle: bundle)
    } else if let parsed = MeshSeqCodec.parseChatMessage(messageText) {
      MeshSeqCodec.displaySummaryText(
        for: messageText,
        parsed: parsed,
        fallbackTitle: meshSeqName(bundle: bundle)
      )
    } else {
      MECPCatalog.displayText(messageText, bundle: bundle)
    }
    if let senderName, !senderName.isEmpty {
      return "\(senderName): \(body)"
    }
    return body
  }

  /// Posts a notification for a direct message.
  public func postDirectMessageNotification(
    from contactName: String,
    contactID: UUID,
    messageText: String,
    messageID: UUID,
    isMuted: Bool = false,
    scope: ReceiveScope? = nil
  ) async {
    guard !isMuted, scope?.isCurrent != false, isAuthorized else { return }

    // Check granular preference (uses cached preferences)
    guard preferences.contactMessagesEnabled else { return }

    // Skip system notification if suppressed (during sync window)
    // Unread counts and badges are updated separately by the caller
    guard !isSuppressingNotifications else { return }

    let content = UNMutableNotificationContent()
    content.title = contactName
    content.body = Self.arrivalBody(messageText: messageText)
    content.sound = preferences.soundEnabled ? .default : nil
    content.categoryIdentifier = NotificationCategory.directMessage.rawValue
    content.userInfo = [
      "contactID": contactID.uuidString,
      "messageID": messageID.uuidString,
      "type": "directMessage"
    ]
    content.threadIdentifier = contactID.uuidString

    // Use current badge count (will be updated after posting)
    if preferences.badgeEnabled {
      content.badge = NSNumber(value: badgeCount + 1)
    }

    let request = UNNotificationRequest(
      identifier: messageID.uuidString,
      content: content,
      trigger: nil
    )

    // Post notification immediately - don't block on badge calculation
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Posts a notification for a channel message.
  public func postChannelMessageNotification(
    channelName: String,
    channelIndex: UInt8,
    radioID: UUID,
    senderName: String?,
    messageText: String,
    messageID: UUID,
    notificationLevel: NotificationLevel,
    hasSelfMention: Bool,
    scope: ReceiveScope
  ) async {
    guard scope.isCurrent, notificationLevel != .muted, notificationLevel != .mentionsOnly || hasSelfMention, isAuthorized else { return }

    // Check granular preference (uses cached preferences)
    guard preferences.channelMessagesEnabled else { return }

    // Skip system notification if suppressed (during sync window)
    guard !isSuppressingNotifications else { return }

    let content = UNMutableNotificationContent()
    content.title = channelName
    content.body = Self.arrivalBody(messageText: messageText, senderName: senderName)
    content.sound = preferences.soundEnabled ? .default : nil
    content.categoryIdentifier = NotificationCategory.channelMessage.rawValue
    content.userInfo = [
      "channelIndex": Int(channelIndex),
      "radioID": radioID.uuidString,
      "messageID": messageID.uuidString,
      "type": "channelMessage"
    ]
    content.threadIdentifier = "channel-\(radioID.uuidString)-\(channelIndex)"

    // Use current badge count (will be updated after posting)
    if preferences.badgeEnabled {
      content.badge = NSNumber(value: badgeCount + 1)
    }

    let request = UNNotificationRequest(
      identifier: messageID.uuidString,
      content: content,
      trigger: nil
    )

    // Post notification immediately
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Posts a notification for a room message.
  public func postRoomMessageNotification(
    roomName: String,
    sessionID: UUID,
    senderName: String?,
    messageText: String,
    messageID: UUID,
    notificationLevel: NotificationLevel,
    scope: ReceiveScope? = nil
  ) async {
    guard notificationLevel != .muted, isAuthorized else { return }

    // Check granular preference
    guard preferences.roomMessagesEnabled else { return }

    // Skip system notification if suppressed (during sync window)
    guard !isSuppressingNotifications else { return }

    let content = UNMutableNotificationContent()
    content.title = roomName
    content.body = Self.arrivalBody(messageText: messageText, senderName: senderName)
    content.sound = preferences.soundEnabled ? .default : nil
    content.categoryIdentifier = NotificationCategory.roomMessage.rawValue
    content.userInfo = [
      "roomName": roomName,
      "sessionID": sessionID.uuidString,
      "messageID": messageID.uuidString,
      "type": "roomMessage"
    ]
    content.threadIdentifier = "room-\(sessionID.uuidString)"

    if preferences.badgeEnabled {
      content.badge = NSNumber(value: badgeCount + 1)
    }

    let request = UNNotificationRequest(
      identifier: messageID.uuidString,
      content: content,
      trigger: nil
    )

    guard scope?.isCurrent != false else { return }
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Posts a notification that a new contact was discovered.
  /// - Parameters:
  ///   - contactName: Display name of the discovered contact
  ///   - contactID: Unique identifier for the contact
  ///   - contactType: Type of node discovered (contact, repeater, or room)
  public func postNewContactNotification(
    contactName: String,
    contactID: UUID,
    contactType: ContactType
  ) async {
    guard isAuthorized else { return }

    // Check granular preference
    guard preferences.newContactDiscoveredEnabled else { return }

    // Per-type filtering
    switch contactType {
    case .chat, .sensor: guard preferences.discoveryContactEnabled else { return }
    case .repeater: guard preferences.discoveryRepeaterEnabled else { return }
    case .room: guard preferences.discoveryRoomEnabled else { return }
    }

    // Get localized title from provider, fallback to English
    let title = stringProvider?.discoveryNotificationTitle(for: contactType)
      ?? defaultDiscoveryTitle(for: contactType)

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = contactName.isEmpty
      ? (stringProvider?.unknownContactName ?? "Unknown Contact")
      : contactName
    content.sound = preferences.soundEnabled ? .default : nil
    content.threadIdentifier = "discovery"
    content.userInfo = [
      "contactID": contactID.uuidString,
      "type": "newContact"
    ]

    let request = UNNotificationRequest(
      identifier: "new-contact-\(contactID.uuidString)",
      content: content,
      trigger: nil
    )

    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Default English titles when no string provider is set.
  func defaultDiscoveryTitle(for type: ContactType) -> String {
    switch type {
    case .chat: "New Contact Discovered"
    case .repeater: "New Repeater Discovered"
    case .room: "New Room Discovered"
    case .sensor: "New Sensor Discovered"
    }
  }

  /// Posts a notification when someone reacts to the user's message.
  /// - Parameters:
  ///   - reactorName: Name of the person who reacted
  ///   - body: Localized notification body text
  ///   - messageID: ID of the message that was reacted to
  ///   - contactID: Contact ID if this is a direct message reaction (nil for channels)
  ///   - channelIndex: Channel index if this is a channel reaction (nil for DMs)
  ///   - radioID: Device ID for channel reactions (nil for DMs)
  public func postReactionNotification(
    reactorName: String,
    body: String,
    messageID: UUID,
    contactID: UUID?,
    channelIndex: UInt8?,
    radioID: UUID?
  ) async {
    guard isAuthorized else { return }

    // Check reaction-specific preference
    guard preferences.reactionNotificationsEnabled else { return }

    // Skip if suppressed (during sync window)
    guard !isSuppressingNotifications else { return }

    let content = UNMutableNotificationContent()
    content.title = reactorName
    content.body = body

    content.sound = preferences.soundEnabled ? .default : nil
    content.categoryIdentifier = NotificationCategory.reaction.rawValue

    // Build userInfo with all identifiers needed for navigation
    var userInfo: [String: Any] = [
      "messageID": messageID.uuidString,
      "type": "reaction"
    ]
    if let contactID {
      userInfo["contactID"] = contactID.uuidString
      content.threadIdentifier = "reaction-contact-\(contactID.uuidString)"
    }
    if let channelIndex, let radioID {
      userInfo["channelIndex"] = Int(channelIndex)
      userInfo["radioID"] = radioID.uuidString
      content.threadIdentifier = "reaction-channel-\(radioID.uuidString)-\(channelIndex)"
    }
    content.userInfo = userInfo

    // Unique identifier per reaction to avoid replacing previous notifications
    let request = UNNotificationRequest(
      identifier: "reaction-\(messageID.uuidString)-\(reactorName)-\(Date().timeIntervalSince1970)",
      content: content,
      trigger: nil
    )

    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Whether a low-battery alert can be submitted. The enabled flag is read on each call.
  public var canPostLowBatteryNotification: Bool {
    let fresh = NotificationPreferences(defaults: notificationDefaults)
    return isAuthorized && fresh.lowBatteryEnabled
  }

  /// Posts a low battery warning notification.
  /// - Returns: `true` when the system accepted the request.
  public func postLowBatteryNotification(
    radioID: UUID,
    deviceName: String,
    batteryPercentage: Int
  ) async -> Bool {
    let fresh = NotificationPreferences(defaults: notificationDefaults)
    guard isAuthorized, fresh.lowBatteryEnabled else { return false }

    let content = UNMutableNotificationContent()
    content.title = stringProvider?.lowBatteryTitle ?? "Low Battery"
    content.body = stringProvider?.lowBatteryBody(deviceName: deviceName, percentage: batteryPercentage)
      ?? "\(deviceName) battery is at \(batteryPercentage)%"
    content.sound = fresh.soundEnabled ? .default : nil
    content.categoryIdentifier = NotificationCategory.lowBattery.rawValue
    content.userInfo = [
      "type": "lowBattery",
      "batteryPercentage": batteryPercentage,
      "radioID": radioID.uuidString
    ]

    let request = UNNotificationRequest(
      identifier: "low-battery-\(radioID.uuidString)",
      content: content,
      trigger: nil
    )

    do {
      try await systemOperations.addNotificationRequest(request)
      return true
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
      return false
    }
  }

  #if DEBUG
    public func setAuthorizedForTesting(_ authorized: Bool) {
      isAuthorized = authorized
      authorizationStatus = authorized ? .authorized : .denied
    }
  #endif

  /// Posts a notification that a quick reply failed to send.
  public func postQuickReplyFailedNotification(
    contactName: String,
    contactID: UUID
  ) async {
    guard isAuthorized else { return }
    let request = Self.quickReplyFailedRequest(
      contactName: contactName,
      contactID: contactID,
      stringProvider: stringProvider
    )
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  /// Posts a notification that a channel quick reply failed to send.
  public func postChannelQuickReplyFailedNotification(
    channelName: String,
    radioID: UUID,
    channelIndex: UInt8
  ) async {
    guard isAuthorized else { return }
    let request = Self.channelQuickReplyFailedRequest(
      channelName: channelName,
      radioID: radioID,
      channelIndex: channelIndex,
      stringProvider: stringProvider
    )
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.warning("Failed to post notification: \(error.localizedDescription)")
    }
  }

  // MARK: - Draft Message Storage

  /// Saves a draft message for a contact when quick reply fails.
  ///
  /// - Important: Draft is stored in-memory only and will be lost if app is force quit.
  ///
  /// - Parameters:
  ///   - contactID: The UUID of the contact
  ///   - text: The draft message text to save
  @MainActor public func saveDraft(for contactID: UUID, text: String) {
    pendingDrafts[contactID.uuidString] = text
  }

  /// Retrieves and removes a draft message for a contact.
  ///
  /// The draft is removed from storage after retrieval (consumed).
  /// Returns `nil` if no draft exists for the contact.
  ///
  /// - Parameter contactID: The UUID of the contact
  /// - Returns: The draft text if one exists, otherwise `nil`
  @MainActor public func consumeDraft(for contactID: UUID) -> String? {
    let key = contactID.uuidString
    guard let draft = pendingDrafts[key] else { return nil }
    pendingDrafts.removeValue(forKey: key)
    return draft
  }

  // MARK: - Badge Management Methods

  /// Refresh preferences if stale (older than 5 seconds)
  /// Note: 5s cache prevents excessive UserDefaults reads during rapid message arrival
  private func refreshPreferencesIfNeeded() {
    let now = Date()
    if cachedPreferences == nil || now.timeIntervalSince(preferencesLastRefreshed) > 5.0 {
      cachedPreferences = NotificationPreferences(defaults: notificationDefaults)
      preferencesLastRefreshed = now
    }
  }

  /// Get current preferences (uses cache)
  private var preferences: NotificationPreferences {
    refreshPreferencesIfNeeded()
    return cachedPreferences ?? NotificationPreferences(defaults: notificationDefaults)
  }

  private static let badgeUpdateDebounce: Duration = .milliseconds(100)

  /// Schedules a coalesced badge refresh without suspending the caller.
  public func scheduleBadgeUpdate(shouldPublish: @escaping @MainActor () -> Bool = { true }) {
    _ = enqueueBadgeUpdate(shouldPublish: shouldPublish)
  }

  /// Cancels any queued debounced badge update on service teardown.
  public func cancelPendingBadgeUpdate() {
    pendingBadgeUpdate?.cancel()
    pendingBadgeUpdate = nil
  }

  /// Updates the app badge count from the database, coalescing rapid arrivals.
  public func updateBadgeCount(shouldPublish: @escaping @MainActor () -> Bool = { true }) async {
    let update = enqueueBadgeUpdate(shouldPublish: shouldPublish)
    await withTaskCancellationHandler {
      await update.value
    } onCancel: {
      update.cancel()
    }
  }

  private func enqueueBadgeUpdate(shouldPublish: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
    pendingBadgeUpdate?.cancel()
    let update = Task {
      try? await Task.sleep(for: Self.badgeUpdateDebounce)
      guard !Task.isCancelled else { return }
      await performBadgeUpdate(shouldPublish: shouldPublish)
    }
    pendingBadgeUpdate = update
    return update
  }

  private func performBadgeUpdate(shouldPublish: @MainActor () -> Bool) async {
    guard let getBadgeCount else { return }
    let counts: (contacts: Int, channels: Int, rooms: Int) = if NotificationPreferences(defaults: notificationDefaults).badgeEnabled {
      await getBadgeCount()
    } else {
      (0, 0, 0)
    }
    guard !Task.isCancelled, self.getBadgeCount != nil, shouldPublish() else { return }
    let prefs = NotificationPreferences(defaults: notificationDefaults)
    let totalUnread = Self.badgeCount(unreadCounts: counts, preferences: prefs)
    if badgeCount != totalUnread {
      badgeCount = totalUnread
    }
    try? await systemOperations.setBadgeCount(totalUnread)
  }

  /// Remove a delivered notification by message ID
  public func removeDeliveredNotification(messageID: UUID) {
    systemOperations.removeDeliveredNotifications([messageID.uuidString])
  }

  public func removeDeliveredNotifications(forContactID contactID: UUID) async {
    await removeDeliveredNotifications(forContactIDs: [contactID])
  }

  /// Removes requests for these contacts with one delivered-request snapshot.
  public func removeDeliveredNotifications(forContactIDs contactIDs: Set<UUID>) async {
    let identifiers = await Self.deliveredNotificationIdentifiers(
      forContactIDs: contactIDs, systemOperations: systemOperations
    )
    if !identifiers.isEmpty { systemOperations.removeDeliveredNotifications(identifiers) }
  }

  public func removeDeliveredNotifications(forChannelIndex channelIndex: UInt8, radioID: UUID) async {
    await removeDeliveredNotifications(forChannelIndices: [channelIndex], radioID: radioID)
  }

  public func removeDeliveredNotifications(forChannelIndices channelIndices: Set<UInt8>, radioID: UUID) async {
    let identifiers = await Self.deliveredNotificationIdentifiers(
      forChannelIndices: channelIndices, radioID: radioID, systemOperations: systemOperations
    )
    if !identifiers.isEmpty { systemOperations.removeDeliveredNotifications(identifiers) }
  }

  public func removeDeliveredNotifications(forRoomSessionID sessionID: UUID) async {
    let identifiers = await Self.deliveredNotificationIdentifiers(
      forRoomSessionID: sessionID, systemOperations: systemOperations
    )
    if !identifiers.isEmpty { systemOperations.removeDeliveredNotifications(identifiers) }
  }
}
