import Foundation
@testable import MC1Services
import MeshCore
import SwiftData
import Testing

@Suite("ContactAvatarSharing")
struct ContactAvatarSharingTests {
  private struct TestFault: Error {}

  private func makeTwoRadioStore() async throws -> (store: PersistenceStore, radioA: UUID, radioB: UUID) {
    let radioA = UUID()
    let radioB = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioA)
    try await store.saveDevice(
      DeviceDTO.testDevice(id: radioB, radioID: radioB, publicKey: Data(repeating: 0x02, count: 32))
    )
    return (store, radioA, radioB)
  }

  private func makeFrame(publicKey: Data, name: String = "Alice") -> ContactFrame {
    ContactFrame(
      publicKey: publicKey,
      type: .chat,
      flags: 0,
      outPathLength: PacketBuilder.floodPathSentinel,
      outPath: Data(),
      name: name,
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0
    )
  }

  @Test
  func `setting replacing and clearing avatar shares across all read paths on other radios`() async throws {
    let (store, radioA, radioB) = try await makeTwoRadioStore()
    let sharedKey = Data(repeating: 0x11, count: 32)
    let photo1 = Data([0xFF, 0xD8, 0x01])
    let photo2 = Data([0xFF, 0xD8, 0x02])

    let contactA = ContactDTO.testContact(
      radioID: radioA,
      publicKey: sharedKey,
      name: "Alice"
    )
    let contactB = ContactDTO.testContact(
      radioID: radioB,
      publicKey: sharedKey,
      name: "Alice",
      isBlocked: true,
      lastMessageDate: Date(timeIntervalSince1970: 1_700_000_000)
    )
    try await store.saveContact(contactA)
    try await store.saveContact(contactB)

    let updatedA = try await store.updateContactAvatar(contactID: contactA.id, imageData: photo1)
    #expect(updatedA.avatarImageData == photo1)
    #expect(try await store.fetchContactAvatarRecordCount() == 1)

    let byList = try await store.fetchContacts(radioID: radioB)
    #expect(byList.first?.avatarImageData == photo1)
    let byConversation = try await store.fetchConversations(radioID: radioB)
    #expect(byConversation.first?.avatarImageData == photo1)
    #expect(try await store.fetchContact(id: contactB.id)?.avatarImageData == photo1)
    #expect(try await store.fetchContact(radioID: radioB, publicKey: sharedKey)?.avatarImageData == photo1)
    #expect(try await store.fetchContact(radioID: radioB, publicKeyPrefix: Data(sharedKey.prefix(6)))?.avatarImageData == photo1)
    let byBlocked = try await store.fetchBlockedContacts(radioID: radioB)
    #expect(byBlocked.first?.avatarImageData == photo1)

    let updatedB = try await store.updateContactAvatar(contactID: contactB.id, imageData: photo2)
    #expect(updatedB.avatarImageData == photo2)
    #expect(try await store.fetchContact(id: contactA.id)?.avatarImageData == photo2)

    _ = try await store.updateContactAvatar(contactID: contactA.id, imageData: nil)
    #expect(try await store.fetchContact(id: contactB.id)?.avatarImageData == nil)
    #expect(try await store.fetchContactAvatarRecordCount() == 0)

    _ = try await store.updateContactAvatar(contactID: contactB.id, imageData: photo1)
    _ = try await store.updateContactAvatar(contactID: contactB.id, imageData: Data())
    #expect(try await store.fetchContact(id: contactA.id)?.avatarImageData == nil)
    #expect(try await store.fetchContactAvatarRecordCount() == 0)
  }

  @Test
  func `new contacts synced on another radio inherit shared avatar and mutations preserve it`() async throws {
    let (store, radioA, radioB) = try await makeTwoRadioStore()
    let batchKey = Data(repeating: 0x21, count: 32)
    let saveKey = Data(repeating: 0x22, count: 32)
    let absentKey = Data(repeating: 0x23, count: 32)
    let repeaterKey = Data(repeating: 0x24, count: 32)
    let photo = Data([0xAA, 0xBB, 0xCC])

    for key in [batchKey, saveKey, absentKey] {
      let row = ContactDTO.testContact(radioID: radioA, publicKey: key, name: "Peer")
      try await store.saveContact(row)
      _ = try await store.updateContactAvatar(contactID: row.id, imageData: photo)
    }

    _ = try await store.batchSaveContacts(radioID: radioB, from: [makeFrame(publicKey: batchKey)])
    let savedB = try await store.saveContact(radioID: radioB, from: makeFrame(publicKey: saveKey))
    let absentB = try await store.insertContactIfAbsent(radioID: radioB, from: makeFrame(publicKey: absentKey))

    let fetchedBatch = try #require(await store.fetchContact(radioID: radioB, publicKey: batchKey))
    #expect(fetchedBatch.avatarImageData == photo)
    #expect(try await store.fetchContact(id: savedB.id)?.avatarImageData == photo)
    #expect(try await store.fetchContact(id: absentB.id)?.avatarImageData == photo)

    let prefCommit = try await store.updateContactLocalPreferences(
      contactID: fetchedBatch.id,
      nickname: .set("Nick"),
      isBlocked: nil,
      isFavorite: nil,
      clearRemoteCLI: false
    )
    #expect(prefCommit.contact.avatarImageData == photo)

    let favUpdated = try await store.updateContactFavorite(contactID: fetchedBatch.id, isFavorite: true)
    #expect(favUpdated.avatarImageData == photo)

    let nilAvatarDTO = ContactDTO.testContact(
      id: fetchedBatch.id,
      radioID: radioB,
      publicKey: batchKey,
      name: "Peer",
      avatarImageData: nil
    )
    try await store.saveContact(nilAvatarDTO)
    #expect(try await store.fetchContact(id: fetchedBatch.id)?.avatarImageData == photo)

    let repeater = ContactDTO.testContact(
      radioID: radioA,
      publicKey: repeaterKey,
      name: "Rep",
      typeRawValue: ContactType.repeater.rawValue
    )
    try await store.saveContact(repeater)
    _ = try await store.updateContactAvatar(contactID: repeater.id, imageData: photo)
    let watchlistUpdated = try await store.updateWatchlistMembership(
      contactID: repeater.id,
      radioID: radioA,
      isMember: true
    )
    #expect(watchlistUpdated.avatarImageData == photo)
  }

  @Test
  func `orphan cleanup keeps avatar while referenced and deletes on last removal with rollback safety`() async throws {
    let (store, radioA, radioB) = try await makeTwoRadioStore()
    let sharedKey = Data(repeating: 0x31, count: 32)
    let photo = Data([0x10, 0x20, 0x30])

    let contactA = ContactDTO.testContact(radioID: radioA, publicKey: sharedKey, name: "Shared")
    let contactB = ContactDTO.testContact(radioID: radioB, publicKey: sharedKey, name: "Shared")
    try await store.saveContact(contactA)
    try await store.saveContact(contactB)
    _ = try await store.updateContactAvatar(contactID: contactA.id, imageData: photo)

    try await store.deleteContact(id: contactA.id)
    #expect(try await store.fetchContactAvatarRecordCount() == 1)
    #expect(try await store.fetchContact(id: contactB.id)?.avatarImageData == photo)

    try await store.deleteContact(id: contactB.id)
    #expect(try await store.fetchContactAvatarRecordCount() == 0)

    let readded = try await store.saveContact(radioID: radioA, from: makeFrame(publicKey: sharedKey))
    #expect(try await store.fetchContact(id: readded.id)?.avatarImageData == nil)

    _ = try await store.updateContactAvatar(contactID: readded.id, imageData: photo)
    await store.setDeleteContactsFaultInjection { throw TestFault() }
    await #expect(throws: TestFault.self) {
      _ = try await store.deleteContacts(radioID: radioA, publicKeys: [sharedKey])
    }
    await store.setDeleteContactsFaultInjection(nil)
    #expect(try await store.fetchContactAvatarRecordCount() == 1)
    #expect(try await store.fetchContact(id: readded.id)?.avatarImageData == photo)

    let contactB2 = ContactDTO.testContact(radioID: radioB, publicKey: sharedKey, name: "Shared")
    try await store.saveContact(contactB2)
    _ = try await store.deleteContacts(radioID: radioA, publicKeys: [sharedKey])
    #expect(try await store.fetchContactAvatarRecordCount() == 1)
    _ = try await store.deleteContacts(radioID: radioB, publicKeys: [sharedKey])
    #expect(try await store.fetchContactAvatarRecordCount() == 0)
  }

  @Test
  func `radio erase and device deletion preserve shared avatars and remove unreferenced ones`() async throws {
    let (store, radioA, radioB) = try await makeTwoRadioStore()
    let radioC = UUID()
    try await store.saveDevice(
      DeviceDTO.testDevice(id: radioC, radioID: radioC, publicKey: Data(repeating: 0x03, count: 32))
    )

    let sharedKey = Data(repeating: 0x41, count: 32)
    let onlyAKey = Data(repeating: 0x42, count: 32)
    let onlyCKey = Data(repeating: 0x43, count: 32)
    let photoShared = Data([0x01])
    let photoA = Data([0x02])
    let photoC = Data([0x03])

    let sharedA = ContactDTO.testContact(radioID: radioA, publicKey: sharedKey, name: "Shared")
    let sharedB = ContactDTO.testContact(radioID: radioB, publicKey: sharedKey, name: "Shared")
    let onlyA = ContactDTO.testContact(radioID: radioA, publicKey: onlyAKey, name: "OnlyA")
    let onlyC = ContactDTO.testContact(radioID: radioC, publicKey: onlyCKey, name: "OnlyC")
    for contact in [sharedA, sharedB, onlyA, onlyC] {
      try await store.saveContact(contact)
    }
    _ = try await store.updateContactAvatar(contactID: sharedA.id, imageData: photoShared)
    _ = try await store.updateContactAvatar(contactID: onlyA.id, imageData: photoA)
    _ = try await store.updateContactAvatar(contactID: onlyC.id, imageData: photoC)

    try await store.deleteDeviceData(id: radioA)
    #expect(try await store.fetchContactAvatarRecordData(publicKey: onlyAKey) == nil)
    #expect(try await store.fetchContactAvatarRecordData(publicKey: sharedKey) == photoShared)

    let deviceB = try #require(await store.fetchDevice(radioID: radioB))
    _ = try await store.beginRadioErase(deviceB)
    try await store.completeRadioErase(radioID: radioB)
    #expect(try await store.fetchContactAvatarRecordData(publicKey: sharedKey) == nil)
    #expect(try await store.fetchContactAvatarRecordData(publicKey: onlyCKey) == photoC)

    try await store.deleteDeviceAndData(id: radioC)
    #expect(try await store.fetchContactAvatarRecordCount() == 0)
  }

  @Test
  func `legacy migration backfills deterministic winners clears legacy column and is idempotent`() async throws {
    let (store, radioA, radioB) = try await makeTwoRadioStore()
    let conflictKey = Data(repeating: 0x51, count: 32)
    let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
    let newerDate = Date(timeIntervalSince1970: 1_700_000_500)
    let olderPhoto = Data([0xAA, 0x01])
    let newerPhoto = Data([0xBB, 0x02])

    let olderContact = ContactDTO.testContact(
      radioID: radioA,
      publicKey: conflictKey,
      name: "Older",
      lastMessageDate: olderDate,
      avatarImageData: olderPhoto
    )
    let newerContact = ContactDTO.testContact(
      radioID: radioB,
      publicKey: conflictKey,
      name: "Newer",
      lastMessageDate: newerDate,
      avatarImageData: newerPhoto
    )
    try await store.insertLegacyContact(olderContact)
    try await store.insertLegacyContact(newerContact)

    try await store.performContactAvatarMigration()
    #expect(try await store.fetchContactAvatarRecordCount() == 1)
    #expect(try await store.fetchContact(id: olderContact.id)?.avatarImageData == newerPhoto)
    #expect(try await store.fetchContact(id: newerContact.id)?.avatarImageData == newerPhoto)
    #expect(try await store.fetchLegacyContactAvatarData(contactID: olderContact.id) == nil)
    #expect(try await store.fetchLegacyContactAvatarData(contactID: newerContact.id) == nil)

    let updatedPhoto = Data([0xCC, 0x03])
    _ = try await store.updateContactAvatar(contactID: olderContact.id, imageData: updatedPhoto)
    try await store.insertLegacyContact(
      ContactDTO.testContact(
        radioID: radioA,
        publicKey: conflictKey,
        name: "Stale",
        avatarImageData: olderPhoto
      )
    )
    try await store.performContactAvatarMigration()
    #expect(try await store.fetchContactAvatarRecordData(publicKey: conflictKey) == updatedPhoto)

    let rescueKey = Data(repeating: 0x52, count: 32)
    let rescuePhoto = Data([0xDD, 0x04])
    let legacyOnA = ContactDTO.testContact(
      radioID: radioA,
      publicKey: rescueKey,
      name: "Rescued",
      avatarImageData: rescuePhoto
    )
    let unmigratedOnB = ContactDTO.testContact(
      radioID: radioB,
      publicKey: rescueKey,
      name: "Rescued",
      avatarImageData: nil
    )
    try await store.insertLegacyContact(legacyOnA)
    try await store.insertLegacyContact(unmigratedOnB)
    try await store.deleteDeviceData(id: radioA)
    #expect(try await store.fetchContact(id: unmigratedOnB.id)?.avatarImageData == rescuePhoto)
  }
}
