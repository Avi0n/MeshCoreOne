import Foundation
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("Telemetry permission writes")
@MainActor
struct TelemetryPermissionWriteTests {
  private func makeMeshContact(key: Data, flags: UInt8) -> MeshContact {
    MeshContact(
      id: key.uppercaseHexString(),
      publicKey: key,
      type: .chat,
      typeRawValue: ContactType.chat.rawValue,
      flags: ContactFlags(rawValue: flags),
      outPathLength: 1,
      outPath: Data([0x11]),
      advertisedName: "Alice",
      lastAdvertisement: Date(timeIntervalSince1970: 0),
      latitude: 0,
      longitude: 0,
      lastModified: Date(timeIntervalSince1970: 0)
    )
  }

  private func collectContactsChangedCount(
    coordinator: SyncCoordinator,
    during operation: () async throws -> Void
  ) async rethrows -> Int {
    let stream = coordinator.dataEvents()
    let counter = Task {
      var count = 0
      for await event in stream {
        if case .contactsChanged = event {
          count += 1
        }
      }
      return count
    }
    do {
      try await operation()
      coordinator.finishDataEvents()
      return await counter.value
    } catch {
      coordinator.finishDataEvents()
      _ = await counter.value
      throw error
    }
  }

  @Test
  func `single category bit round trips with favorite and remote CLI intact and notifies once`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let preservedFlags = ContactFlags.favorite.rawValue | ContactFlags.remoteCLIAllowed.rawValue
    let contact = ContactDTO.testContact(radioID: radioID, flags: preservedFlags)
    try await store.saveContact(contact)
    await session.seedRadioContact(makeMeshContact(key: contact.publicKey, flags: preservedFlags))

    var saved: ContactDTO?
    let notifications = try await collectContactsChangedCount(coordinator: coordinator) {
      saved = try await service.setTelemetryPermissions(
        contact.id,
        telemetryBits: [.telemetryLocation]
      )
    }

    let expectedFlags = preservedFlags | ContactFlags.telemetryLocation.rawValue
    #expect(saved?.flags == expectedFlags)
    let persisted = try #require(try await store.fetchContact(id: contact.id))
    #expect(persisted.flags == expectedFlags)
    let calls = await session.changeContactFlagsCalls
    #expect(calls.count == 1)
    #expect(calls.first?.flags.rawValue == expectedFlags)
    #expect(notifications == 1)
  }

  @Test
  func `matching radio bits reconcile diverging local store without radio write`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let contact = ContactDTO.testContact(radioID: radioID, flags: 0x04)
    try await store.saveContact(contact)
    await session.seedRadioContact(makeMeshContact(key: contact.publicKey, flags: 0x06))

    var saved: ContactDTO?
    let notifications = try await collectContactsChangedCount(coordinator: coordinator) {
      saved = try await service.setTelemetryPermissions(
        contact.id,
        telemetryBits: ContactFlags(rawValue: 0x06)
      )
    }

    #expect(saved?.flags == 0x06)
    let persisted = try #require(try await store.fetchContact(id: contact.id))
    #expect(persisted.flags == 0x06)
    #expect(await session.changeContactFlagsCalls.isEmpty)
    #expect(notifications == 1)
  }

  @Test
  func `matching radio and local bits perform full no-op`() async throws {
    let radioID = UUID()
    let store = MockPersistenceStore()
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let contact = ContactDTO.testContact(radioID: radioID, flags: 0x06)
    try await store.saveContact(contact)
    await session.seedRadioContact(makeMeshContact(key: contact.publicKey, flags: 0x06))

    var returned: ContactDTO?
    let notifications = try await collectContactsChangedCount(coordinator: coordinator) {
      returned = try await service.setTelemetryPermissions(
        contact.id,
        telemetryBits: ContactFlags(rawValue: 0x06)
      )
    }

    #expect(returned?.flags == 0x06)
    #expect(await session.changeContactFlagsCalls.isEmpty)
    #expect(await store.updateContactTelemetryPermissionsCallCount == 0)
    #expect(notifications == 0)
  }

  @Test
  func `missing local row throws without radio write or notification`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let notifications = await collectContactsChangedCount(coordinator: coordinator) {
      await #expect {
        try await service.setTelemetryPermissions(UUID(), telemetryBits: .telemetryAll)
      } throws: { error in
        guard case ContactServiceError.contactNotFound = error else { return false }
        return true
      }
    }

    #expect(await session.changeContactFlagsCalls.isEmpty)
    #expect(notifications == 0)
  }

  @Test
  func `missing radio contact throws without store write or notification`() async throws {
    let radioID = UUID()
    let store = MockPersistenceStore()
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let contact = ContactDTO.testContact(radioID: radioID, flags: 0x00)
    try await store.saveContact(contact)

    let notifications = await collectContactsChangedCount(coordinator: coordinator) {
      await #expect {
        try await service.setTelemetryPermissions(contact.id, telemetryBits: .telemetryAll)
      } throws: { error in
        guard case ContactServiceError.contactNotFound = error else { return false }
        return true
      }
    }

    #expect(await store.updateContactTelemetryPermissionsCallCount == 0)
    #expect(await session.changeContactFlagsCalls.isEmpty)
    #expect(notifications == 0)
  }

  @Test
  func `local row deleted during radio write throws without second radio write or notification`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let coordinator = SyncCoordinator()
    let service = ContactService(
      session: session,
      dataStore: store,
      syncCoordinator: coordinator,
      cleanupCoordinator: nil
    )

    let contact = ContactDTO.testContact(radioID: radioID, flags: 0x00)
    try await store.saveContact(contact)
    await session.seedRadioContact(makeMeshContact(key: contact.publicKey, flags: 0x00))

    let contactID = contact.id
    await session.setChangeContactFlagsHold { @Sendable in
      try await store.deleteContact(id: contactID)
    }

    let notifications = await collectContactsChangedCount(coordinator: coordinator) {
      await #expect {
        try await service.setTelemetryPermissions(contact.id, telemetryBits: .telemetryAll)
      } throws: { error in
        guard case ContactServiceError.contactNotFound = error else { return false }
        return true
      }
    }

    #expect(await session.changeContactFlagsCalls.count == 1)
    #expect(notifications == 0)
  }
}
