import Foundation
@testable import MC1Services
import MeshCore
import os
import Testing
import UserNotifications

@Suite("Contact deletion batching")
struct ContactDeletionBatchTests {
  @Test
  func `Full sync groups deletion updates while immediately cleaning each contact`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID, maxChannels: 8)
    var ids: Set<UUID> = []
    for byte: UInt8 in [2, 3, 4] {
      let contact = try await store.saveContact(radioID: radioID, from: frame(byte))
      ids.insert(contact.id)
    }
    let cleanup = RecordingCleanup()
    let service = ContactService(
      session: MockMeshCoreSession(), dataStore: store,
      syncCoordinator: nil, cleanupCoordinator: cleanup
    )

    _ = try await service.syncContacts(radioID: radioID, since: nil)

    #expect(try await store.fetchContacts(radioID: radioID).isEmpty)
    #expect(await cleanup.immediateIDs == ids)
    #expect(await cleanup.updateBatches == [ids])
    #expect(await cleanup.singleCleanupCount == 0)
  }

  @Test
  func `Full sync flushes committed deletions when the next save fails`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID, maxChannels: 8)
    for byte: UInt8 in [2, 3, 4] {
      _ = try await store.saveContact(radioID: radioID, from: frame(byte))
    }
    let saves = OSAllocatedUnfairLock(initialState: 0)
    await store.setDeleteContactsFaultInjection {
      let count = saves.withLock { value in
        value += 1
        return value
      }
      if count == 2 { throw TestError.saveFailed }
    }
    let cleanup = RecordingCleanup()
    let service = ContactService(
      session: MockMeshCoreSession(), dataStore: store,
      syncCoordinator: nil, cleanupCoordinator: cleanup
    )

    await #expect(throws: TestError.self) {
      try await service.syncContacts(radioID: radioID, since: nil)
    }

    #expect(try await store.fetchContacts(radioID: radioID).count == 2)
    let deletedIDs = await cleanup.immediateIDs
    #expect(deletedIDs.count == 1)
    #expect(await cleanup.updateBatches == [deletedIDs])
  }

  @Test
  func `Full sync checkpoints updates and flushes the remainder`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID, maxChannels: 8)
    for byte: UInt8 in 2...22 {
      _ = try await store.saveContact(radioID: radioID, from: frame(byte))
    }
    let cleanup = RecordingCleanup()
    let service = ContactService(
      session: MockMeshCoreSession(), dataStore: store,
      syncCoordinator: nil, cleanupCoordinator: cleanup
    )
    _ = try await service.syncContacts(radioID: radioID, since: nil)

    #expect(await cleanup.updateBatches.map(\.count) == [20, 1])
    #expect(await cleanup.immediateIDs.count == 21)
  }

  @Test
  @MainActor
  func `Deleting a room contact clears delivered notifications for its room session`() async throws {
    let radioID = UUID()
    let suite = "test.room-cleanup.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let store = try await PersistenceStore.createTestDataStore(radioID: radioID, maxChannels: 8)
    let roomKey = Data(repeating: 0x42, count: ProtocolLimits.publicKeySize)
    let roomSession = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: roomKey,
      name: "Room",
      role: .roomServer
    )
    try await store.saveRemoteNodeSessionDTO(roomSession)
    let otherSessionID = UUID()

    let roomContent = UNMutableNotificationContent()
    roomContent.userInfo = ["sessionID": roomSession.id.uuidString]
    let otherContent = UNMutableNotificationContent()
    otherContent.userInfo = ["sessionID": otherSessionID.uuidString]
    let requests = [
      UNNotificationRequest(identifier: "room-1", content: roomContent, trigger: nil),
      UNNotificationRequest(identifier: "other-1", content: otherContent, trigger: nil)
    ]
    var removed: [String] = []
    let notificationService = NotificationService(
      notificationDefaults: defaults,
      systemOperations: .init(
        setBadgeCount: { _ in },
        deliveredRequests: { requests },
        removeDeliveredNotifications: { removed.append(contentsOf: $0) }
      )
    )
    let session = MeshCoreSession(transport: MockTransport())
    let remoteNodeService = RemoteNodeService(
      session: session,
      clock: session.clock,
      dataStore: store,
      keychainService: KeychainService(),
      contactRadioOwner: ContactRadioOwner(),
      textRulesPreference: { nil },
      receiveLifetime: ReceiveScope.Lifetime(),
      radioID: radioID
    )
    let coordinator = ContactCleanupCoordinator(
      dataStore: store,
      syncCoordinator: SyncCoordinator(),
      notificationService: notificationService,
      remoteNodeService: remoteNodeService,
      radioID: radioID
    )

    await coordinator.handleDeletions(publicKeys: [roomKey])

    #expect(removed == ["room-1"])
    #expect(try await store.fetchRemoteNodeSession(id: roomSession.id) == nil)
  }

  private enum TestError: Error { case saveFailed }

  private func frame(_ byte: UInt8) -> ContactFrame {
    ContactFrame(
      publicKey: Data(repeating: byte, count: ProtocolLimits.publicKeySize),
      type: .chat, flags: 0, outPathLength: 0, outPath: Data(),
      name: "Contact \(byte)", lastAdvertTimestamp: 0,
      latitude: 0, longitude: 0, lastModified: 0
    )
  }

  private actor RecordingCleanup: ContactCleanupHandling {
    var immediateIDs: Set<UUID> = []
    var updateBatches: [Set<UUID>] = []
    var singleCleanupCount = 0

    func handleCleanup(contactID: UUID, reason: ContactCleanupReason, publicKey: Data) {
      singleCleanupCount += 1
    }

    func handleDeletion(contactID: UUID, publicKey: Data) {
      immediateIDs.insert(contactID)
    }

    func handleDeletions(publicKeys: Set<Data>) {}

    func flushDeletionUpdates(contactIDs: Set<UUID>, updateBadge: Bool) {
      updateBatches.append(contactIDs)
    }
  }
}
