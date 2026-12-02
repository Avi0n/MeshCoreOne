import Foundation

/// Runs the cross-service side effects of a contact lifecycle change:
/// channel-message deletion and blocked-name cache refresh on block,
/// notification cleanup and badge updates, and remote node session removal
/// on delete. Built by `ServiceContainer` and injected into `ContactService`.
///
/// Holds the collaborating services directly, never the `ServiceContainer`,
/// so a torn-down container cannot be kept alive through this coordinator.
struct ContactCleanupCoordinator: ContactCleanupHandling {
  private let dataStore: any ContactPersisting & RoomPersisting
  private let syncCoordinator: SyncCoordinator
  private let notificationService: NotificationService
  private let remoteNodeService: RemoteNodeService
  private let radioID: UUID

  init(
    dataStore: any ContactPersisting & RoomPersisting,
    syncCoordinator: SyncCoordinator,
    notificationService: NotificationService,
    remoteNodeService: RemoteNodeService,
    radioID: UUID
  ) {
    self.dataStore = dataStore
    self.syncCoordinator = syncCoordinator
    self.notificationService = notificationService
    self.remoteNodeService = remoteNodeService
    self.radioID = radioID
  }

  func handleCleanup(contactID: UUID, reason: ContactCleanupReason, publicKey: Data) async {
    if reason == .deleted {
      await handleDeletion(contactID: contactID, publicKey: publicKey)
      await flushDeletionUpdates(contactIDs: [contactID])
      return
    }

    // Refresh blocked names cache and delete channel messages on block
    if reason == .blocked || reason == .unblocked, let contact = try? await dataStore.fetchContact(id: contactID) {
      if reason == .blocked {
        try? await dataStore.deleteChannelMessages(
          fromSender: contact.name, radioID: contact.radioID
        )
      }
      await syncCoordinator.refreshBlockedContactsCache(
        radioID: contact.radioID, dataStore: dataStore
      )
      await syncCoordinator.notifyConversationsChanged()
    }

    if reason == .blocked {
      await notificationService.removeDeliveredNotifications(forContactID: contactID)
    }

    // Update badge count
    await notificationService.updateBadgeCount()
  }

  func handleDeletion(contactID: UUID, publicKey: Data) async {
    await handleDeletions(publicKeys: [publicKey])
  }

  func handleDeletions(publicKeys: Set<Data>) async {
    guard !publicKeys.isEmpty else { return }
    guard let sessions = try? await dataStore.fetchRemoteNodeSessions(radioID: radioID) else {
      return
    }
    for session in sessions where publicKeys.contains(session.publicKey) {
      if session.isRoom {
        await notificationService.removeDeliveredNotifications(forRoomSessionID: session.id)
      }
      try? await remoteNodeService.removeSession(id: session.id, publicKey: session.publicKey)
    }
  }

  func flushDeletionUpdates(contactIDs: Set<UUID>, updateBadge: Bool) async {
    guard !contactIDs.isEmpty else { return }
    await notificationService.removeDeliveredNotifications(forContactIDs: contactIDs)
    await syncCoordinator.refreshBlockedContactsCache(radioID: radioID, dataStore: dataStore)
    if updateBadge {
      await notificationService.updateBadgeCount()
    }
    await syncCoordinator.notifyConversationsChanged()
  }
}
