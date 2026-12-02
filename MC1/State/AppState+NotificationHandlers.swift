import Foundation
import MC1Services

// MARK: - Notification Handlers

extension AppState {
  /// Configures the active service container's `NotificationActionHandler`.
  func configureNotificationHandlers() {
    guard let services else { return }

    services.notificationActionHandler.configure(
      isConnectionReady: { [weak self, weak services] radioID in
        guard let self, let services else { return false }
        return self.services === services
          && connectionState == .ready
          && connectedDevice?.radioID == radioID
      },
      localNodeName: { [weak self] in self?.connectedDevice?.nodeName },
      onSaveDraft: { [weak self] contactID, text in
        self?.savePendingDirectReply(text, forContactID: contactID)
      }
    )
  }

  /// Routes user notification responses across connected and disconnected states.
  func handleNotificationAction(
    _ action: NotificationUserAction,
    systemOperations: NotificationService.SystemOperations = .live
  ) async {
    switch action {
    case let .directMessageReply(contactID, text):
      if let services {
        await services.notificationActionHandler.handleQuickReply(contactID: contactID, text: text)
        return
      }
      savePendingDirectReply(text, forContactID: contactID)
      guard let activeRadioID = currentRadioID,
            let contact = try? await connectionManager.persistenceStore.fetchContact(id: contactID),
            contact.radioID == activeRadioID else {
        return
      }
      await NotificationService.postQuickReplyFailedNotification(
        contactName: contact.displayName,
        contactID: contactID,
        stringProvider: NotificationStringProviderImpl()
      )

    case let .channelReply(radioID, channelIndex, text):
      if let services {
        await services.notificationActionHandler.handleChannelQuickReply(
          radioID: radioID,
          channelIndex: channelIndex,
          text: text
        )
        return
      }
      guard let activeRadioID = currentRadioID, radioID == activeRadioID else { return }
      let strings = NotificationStringProviderImpl()
      let channel = try? await connectionManager.persistenceStore.fetchChannel(radioID: radioID, index: channelIndex)
      let channelName = channel?.name ?? strings.defaultChannelName(index: Int(channelIndex))
      await NotificationService.postChannelQuickReplyFailedNotification(
        channelName: channelName,
        radioID: radioID,
        channelIndex: channelIndex,
        stringProvider: strings
      )

    case let .directMessageMarkAsRead(contactID, messageID):
      await markNotificationAsRead(systemOperations: systemOperations) { store in
        try? await store.markMessageAsRead(id: messageID)
        try? await store.clearUnreadCount(contactID: contactID)
        try? await store.clearUnreadMentionCount(contactID: contactID)
        return await NotificationService.deliveredNotificationIdentifiers(
          forContactID: contactID,
          systemOperations: systemOperations
        )
      }

    case let .channelMarkAsRead(radioID, channelIndex, messageID):
      await markNotificationAsRead(systemOperations: systemOperations) { store in
        try? await store.markMessageAsRead(id: messageID)
        try? await store.clearChannelUnreadCount(radioID: radioID, index: channelIndex)
        return await NotificationService.deliveredNotificationIdentifiers(
          forChannelIndex: channelIndex,
          radioID: radioID,
          systemOperations: systemOperations
        )
      }

    case let .roomMarkAsRead(sessionID, _):
      await markNotificationAsRead(systemOperations: systemOperations) { store in
        try? await store.resetRoomUnreadCount(sessionID)
        return await NotificationService.deliveredNotificationIdentifiers(
          forRoomSessionID: sessionID,
          systemOperations: systemOperations
        )
      }

    case .directMessageTap, .newContactTap, .channelTap, .reactionTap, .roomTap:
      guard let store = offlineDataStore, let activeRadioID = currentRadioID else { return }
      await navigation.handleNotificationTap(
        action,
        dataStore: store,
        activeRadioID: activeRadioID,
        manualAddContacts: connectedDevice?.manualAddContacts == true
      )
    }
  }

  private func markNotificationAsRead(
    systemOperations: NotificationService.SystemOperations,
    work: (PersistenceStore) async -> [String]
  ) async {
    let store = connectionManager.persistenceStore
    let identifiers = await work(store)
    if !identifiers.isEmpty {
      systemOperations.removeDeliveredNotifications(identifiers)
    }
    if let notificationService = services?.notificationService {
      notificationService.scheduleBadgeUpdate()
    } else if let activeRadioID = currentRadioID {
      let counts = await (try? store.getTotalUnreadCounts(radioID: activeRadioID)) ?? (0, 0, 0)
      await NotificationService.updateAppIconBadge(
        unreadCounts: counts,
        notificationDefaults: defaults,
        systemOperations: systemOperations
      )
    } else {
      await NotificationService.updateAppIconBadge(
        unreadCounts: (0, 0, 0),
        notificationDefaults: defaults,
        systemOperations: systemOperations
      )
    }
    refreshConversations()
  }

  /// Handle posting a notification when someone reacts to the user's message
  func handleReactionNotification(messageID: UUID) async {
    guard let services else { return }
    await services.notificationActionHandler.handleReactionNotification(messageID: messageID)
  }
}
