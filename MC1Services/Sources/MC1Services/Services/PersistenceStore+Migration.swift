import Foundation
import os
import SwiftData

extension PersistenceStore {
  private static let migrationLogger = Logger(subsystem: "com.mc1", category: "RadioIDMigration")
  static let radioIDMigrationKey = "hasPopulatedRadioIDs"

  /// One-time migration: populate radioID on all Devices and propagate to children,
  /// then backfill deduplicationKey on outgoing Messages with nil keys.
  public func performRadioIDMigration(defaults: UserDefaults = .standard) throws {
    guard !defaults.bool(forKey: Self.radioIDMigrationKey) else { return }

    // Step 1: For each Device, children's radioID column still contains the old BLE UUID
    // (device.id) due to the @Attribute(originalName: "deviceID") rename. Generate a new
    // radioID for each Device and propagate to all children.
    let devices = try modelContext.fetch(FetchDescriptor<Device>())

    let lastDeviceIDString = defaults.string(forKey: PersistenceKeys.lastConnectedDeviceID)
    let lastDeviceID = lastDeviceIDString.flatMap(UUID.init)
    var mappedRadioID: UUID?

    for device in devices {
      let newRadioID = UUID()
      let oldRadioID = device.id
      device.radioID = newRadioID

      if oldRadioID == lastDeviceID {
        mappedRadioID = newRadioID
      }

      let targetOldID = oldRadioID

      let contacts = try modelContext.fetch(FetchDescriptor<Contact>(predicate: #Predicate { $0.radioID == targetOldID }))
      for contact in contacts {
        contact.radioID = newRadioID
      }

      let channels = try modelContext.fetch(FetchDescriptor<Channel>(predicate: #Predicate { $0.radioID == targetOldID }))
      for channel in channels {
        channel.radioID = newRadioID
      }

      let messages = try modelContext.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.radioID == targetOldID }))
      for message in messages {
        message.radioID = newRadioID
      }

      let reactions = try modelContext.fetch(FetchDescriptor<Reaction>(predicate: #Predicate { $0.radioID == targetOldID }))
      for reaction in reactions {
        reaction.radioID = newRadioID
      }

      let sessions = try modelContext.fetch(FetchDescriptor<RemoteNodeSession>(predicate: #Predicate { $0.radioID == targetOldID }))
      for session in sessions {
        session.radioID = newRadioID
      }

      let paths = try modelContext.fetch(FetchDescriptor<SavedTracePath>(predicate: #Predicate { $0.radioID == targetOldID }))
      for path in paths {
        path.radioID = newRadioID
      }

      let nodes = try modelContext.fetch(FetchDescriptor<DiscoveredNode>(predicate: #Predicate { $0.radioID == targetOldID }))
      for node in nodes {
        node.radioID = newRadioID
      }

      let blocked = try modelContext.fetch(FetchDescriptor<BlockedChannelSender>(predicate: #Predicate { $0.radioID == targetOldID }))
      for sender in blocked {
        sender.radioID = newRadioID
      }

      let logs = try modelContext.fetch(FetchDescriptor<RxLogEntry>(predicate: #Predicate { $0.radioID == targetOldID }))
      for log in logs {
        log.radioID = newRadioID
      }
    }

    // Step 2: Backfill deduplicationKey on outgoing messages with nil keys.
    // Only outgoing (directionRawValue == 1); incoming messages get keys during re-sync.
    let outgoingDirection = MessageDirection.outgoing.rawValue
    let nilKeyPredicate = #Predicate<Message> { message in
      message.deduplicationKey == nil && message.directionRawValue == outgoingDirection
    }
    let messagesNeedingKeys = try modelContext.fetch(FetchDescriptor(predicate: nilKeyPredicate))

    for message in messagesNeedingKeys {
      message.deduplicationKey = DeduplicationKey.contentBased(
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        senderNodeName: message.senderNodeName,
        timestamp: message.timestamp,
        content: message.text
      )
    }

    try modelContext.save()

    if let mappedRadioID {
      defaults.set(mappedRadioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)
    } else if lastDeviceID != nil {
      Self.migrationLogger.warning("lastConnectedDeviceID did not match any stored device; lastConnectedRadioID not backfilled")
    }

    defaults.set(true, forKey: Self.radioIDMigrationKey)

    Self.migrationLogger.info("radioID migration complete: \(devices.count) devices, \(messagesNeedingKeys.count) dedup keys backfilled")
  }

  /// Resets the migration flag (for testing only).
  public func resetRadioIDMigrationFlag(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: Self.radioIDMigrationKey)
  }

  // MARK: - Channel flood scope corrective migration

  private static let floodScopeMigrationKey = "hasMigratedChannelFloodScope"
  private static let floodScopeMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "ChannelFloodScopeMigration"
  )

  /// One-time migration: pre-existing rows were persisted before the flood-scope mode
  /// column existed and all come up with the default `.inherit` value, even when they
  /// had a per-channel `regionScope` override. Promote those to `.specific` so the
  /// user's prior choice keeps working. Rows whose `regionScope` was nil keep
  /// `.inherit` — corrective semantics, so the device default applies.
  public func performChannelFloodScopeMigration(defaults: UserDefaults = .standard) throws {
    guard !defaults.bool(forKey: Self.floodScopeMigrationKey) else { return }

    let inheritRaw = ChannelFloodScopeStorage.Mode.inherit.rawValue
    let specificRaw = ChannelFloodScopeStorage.Mode.specific.rawValue

    let predicate = #Predicate<Channel> { channel in
      channel.regionScope != nil && channel.floodScopeModeRawValue == inheritRaw
    }
    let channels = try modelContext.fetch(FetchDescriptor(predicate: predicate))
    for channel in channels {
      channel.floodScopeModeRawValue = specificRaw
    }
    try modelContext.save()

    defaults.set(true, forKey: Self.floodScopeMigrationKey)

    Self.floodScopeMigrationLogger.info(
      "channel flood-scope migration complete: \(channels.count) rows promoted to .specific"
    )
  }

  /// Resets the migration flag (for testing only).
  public func resetChannelFloodScopeMigrationFlag(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: Self.floodScopeMigrationKey)
  }

  // MARK: - Repeater unread-count corrective migration

  private static let repeaterUnreadMigrationKey = "hasMigratedRepeaterUnreadCounts"
  private static let repeaterUnreadMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "RepeaterUnreadMigration"
  )

  /// One-time migration: prior versions counted unread on repeater-type contacts and
  /// repeater-role node sessions toward the OS badge, even though those records are
  /// filtered out of the chats list and so unreachable to the user. Zero out any
  /// accumulated counters so the badge drops to a sane number on first launch after
  /// upgrading. The predicate fix in `getTotalUnreadCounts` prevents new accumulation
  /// from inflating the badge; this sweep clears the historical residue.
  public func performRepeaterUnreadCountMigration(defaults: UserDefaults = .standard) throws {
    guard !defaults.bool(forKey: Self.repeaterUnreadMigrationKey) else { return }

    let repeaterContactRaw = ContactType.repeater.rawValue
    let contactPredicate = #Predicate<Contact> { contact in
      contact.typeRawValue == repeaterContactRaw &&
        (contact.unreadCount > 0 || contact.unreadMentionCount > 0)
    }
    let contacts = try modelContext.fetch(FetchDescriptor(predicate: contactPredicate))
    for contact in contacts {
      contact.unreadCount = 0
      contact.unreadMentionCount = 0
    }

    let repeaterRoleRaw = RemoteNodeRole.repeater.rawValue
    let sessionPredicate = #Predicate<RemoteNodeSession> { session in
      session.roleRawValue == repeaterRoleRaw && session.unreadCount > 0
    }
    let sessions = try modelContext.fetch(FetchDescriptor(predicate: sessionPredicate))
    for session in sessions {
      session.unreadCount = 0
    }

    try modelContext.save()

    defaults.set(true, forKey: Self.repeaterUnreadMigrationKey)

    Self.repeaterUnreadMigrationLogger.info(
      "repeater unread migration complete: \(contacts.count) contacts, \(sessions.count) sessions cleared"
    )
  }

  /// Resets the migration flag (for testing only).
  public func resetRepeaterUnreadMigrationFlag(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: Self.repeaterUnreadMigrationKey)
  }

  // MARK: - Chat pin split

  private static let chatPinMigrationKey = "hasSplitChatPins"
  private static let chatPinMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "ChatPinMigration"
  )

  /// One-time copy: contacts that are already favorites start pinned. Later
  /// favorites stay unpinned. The flag is set only after the save succeeds.
  public func performChatPinMigration(defaults: UserDefaults = .standard) throws {
    guard !defaults.bool(forKey: Self.chatPinMigrationKey) else { return }

    let contacts = try modelContext.fetch(
      FetchDescriptor<Contact>(predicate: #Predicate { $0.isFavorite })
    )
    for contact in contacts {
      contact.isPinned = true
    }
    try modelContext.save()
    defaults.set(true, forKey: Self.chatPinMigrationKey)

    Self.chatPinMigrationLogger.info(
      "chat pin migration complete: \(contacts.count) favorites pinned"
    )
  }

  // MARK: - Message sortDate normalization

  /// Normalizes every message's `sortDate` to its `createdAt`, guarded by a one-time flag.
  /// Shared by the backfill and reset migrations, which differ only in which flag gates
  /// them and what they log. Returns the row count, or `nil` when the flag was already set
  /// and the migration was skipped.
  private func normalizeMessageSortDates(flagKey: String, defaults: UserDefaults) throws -> Int? {
    guard !defaults.bool(forKey: flagKey) else { return nil }

    let messages = try modelContext.fetch(FetchDescriptor<Message>())
    for message in messages {
      message.sortDate = message.createdAt
    }
    try modelContext.save()

    defaults.set(true, forKey: flagKey)
    return messages.count
  }

  // MARK: - Message sortDate backfill migration

  private static let sortDateBackfillMigrationKey = "hasBackfilledMessageSortDate"
  private static let sortDateBackfillMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "SortDateBackfillMigration"
  )

  /// One-time backfill: pre-existing rows were persisted before the `sortDate`
  /// column existed and come up with the `Date.distantPast` schema default.
  /// Set `sortDate` to `createdAt` on every row so the date-header grouping
  /// preserves their current display order. This runs once at launch before
  /// any sync, so every row present is a pre-feature row.
  public func performSortDateBackfillMigration(defaults: UserDefaults = .standard) throws {
    guard let count = try normalizeMessageSortDates(flagKey: Self.sortDateBackfillMigrationKey, defaults: defaults) else { return }

    Self.sortDateBackfillMigrationLogger.info(
      "sortDate backfill complete: \(count) messages backfilled"
    )
  }

  /// Resets the migration flag (for testing only).
  public func resetSortDateBackfillMigrationFlag(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: Self.sortDateBackfillMigrationKey)
  }

  // MARK: - Message sortDate reset migration

  private static let sortDateResetMigrationKey = "hasResetMessageSortDate"
  private static let sortDateResetMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "SortDateResetMigration"
  )

  /// One-time reset: an interim build derived `sortDate` from the sender's send time,
  /// which buried just-synced backlog deep in scrollback. The original backfill
  /// (`performSortDateBackfillMigration`) already ran on those installs, so its flag is
  /// set and it can no longer touch the rows. Re-normalize every row's `sortDate` to
  /// `createdAt` so block-at-reconnect ordering starts from a clean receive-time baseline;
  /// subsequent syncs derive a fresh drain anchor per batch. Runs once at launch before
  /// any sync, so every row present is a pre-feature row.
  public func performSortDateResetMigration(defaults: UserDefaults = .standard) throws {
    guard let count = try normalizeMessageSortDates(flagKey: Self.sortDateResetMigrationKey, defaults: defaults) else { return }

    Self.sortDateResetMigrationLogger.info(
      "sortDate reset complete: \(count) messages re-normalized to createdAt"
    )
  }

  /// Resets the migration flag (for testing only).
  public func resetSortDateResetMigrationFlag(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: Self.sortDateResetMigrationKey)
  }
}
