import Foundation
import MeshCore
import os
import SwiftData

public extension PersistenceStore {
  private static let contactAvatarMigrationLogger = Logger(
    subsystem: "com.mc1",
    category: "ContactAvatarMigration"
  )

  /// Migrates legacy per-contact `avatarImageData` blobs into the shared
  /// `ContactAvatarRecord` table and clears the legacy column in one save.
  func performContactAvatarMigration() throws {
    let predicate = #Predicate<Contact> { $0.avatarImageData != nil }
    let legacyContacts = try modelContext.fetch(FetchDescriptor(predicate: predicate))
    guard !legacyContacts.isEmpty else {
      hasMigratedLegacyContactAvatars = true
      return
    }

    try commitDeferredWrites()

    var groupedByHex: [String: [Contact]] = [:]
    var emptyKeyRows: [Contact] = []
    for contact in legacyContacts {
      if let hex = Self.avatarKey(for: contact.publicKey) {
        groupedByHex[hex, default: []].append(contact)
      } else {
        emptyKeyRows.append(contact)
      }
    }

    let existingHexes: Set<String>
    if groupedByHex.isEmpty {
      existingHexes = []
    } else {
      let existingRecords = try fetchInChunks(keys: Array(groupedByHex.keys)) { chunk in
        let recordPredicate = #Predicate<ContactAvatarRecord> { chunk.contains($0.publicKeyHex) }
        return try modelContext.fetch(FetchDescriptor(predicate: recordPredicate))
      }
      existingHexes = Set(existingRecords.map(\.publicKeyHex))
    }

    var insertedCount = 0
    for (hex, rows) in groupedByHex {
      if !existingHexes.contains(hex), let winner = Self.preferredLegacyAvatarOwner(in: rows),
         let winnerData = Self.normalizedAvatarData(winner.avatarImageData) {
        modelContext.insert(ContactAvatarRecord(publicKeyHex: hex, imageData: winnerData))
        insertedCount += 1
      }
      for row in rows {
        row.avatarImageData = nil
      }
    }
    for row in emptyKeyRows {
      row.avatarImageData = nil
    }

    do {
      try modelContext.save()
    } catch {
      modelContext.rollback()
      throw error
    }
    hasMigratedLegacyContactAvatars = true

    Self.contactAvatarMigrationLogger.info(
      "contact avatar migration complete: \(legacyContacts.count) legacy rows cleared, \(insertedCount) shared avatars created"
    )
  }
}

extension PersistenceStore {
  static func avatarKey(for publicKey: Data) -> String? {
    guard !publicKey.isEmpty else { return nil }
    return publicKey.hexString
  }

  static func normalizedAvatarData(_ data: Data?) -> Data? {
    guard let data, !data.isEmpty else { return nil }
    return data
  }

  static func avatarCandidateOutranks(
    _ lhs: (lastMessageDate: Date?, lastHeardTimestamp: UInt32, lastModified: UInt32, id: UUID),
    _ rhs: (lastMessageDate: Date?, lastHeardTimestamp: UInt32, lastModified: UInt32, id: UUID)
  ) -> Bool {
    let lhsDate = lhs.lastMessageDate ?? .distantPast
    let rhsDate = rhs.lastMessageDate ?? .distantPast
    if lhsDate != rhsDate { return lhsDate > rhsDate }
    if lhs.lastHeardTimestamp != rhs.lastHeardTimestamp {
      return lhs.lastHeardTimestamp > rhs.lastHeardTimestamp
    }
    if lhs.lastModified != rhs.lastModified {
      return lhs.lastModified > rhs.lastModified
    }
    return lhs.id.uuidString < rhs.id.uuidString
  }

  private static func preferredLegacyAvatarOwner(in contacts: [Contact]) -> Contact? {
    var best: Contact?
    for contact in contacts {
      guard normalizedAvatarData(contact.avatarImageData) != nil else { continue }
      guard let current = best else {
        best = contact
        continue
      }
      if avatarCandidateOutranks(
        (contact.lastMessageDate, contact.lastHeardTimestamp, contact.lastModified, contact.id),
        (current.lastMessageDate, current.lastHeardTimestamp, current.lastModified, current.id)
      ) {
        best = contact
      }
    }
    return best
  }

  func ensureLegacyContactAvatarsMigrated() throws {
    guard !hasMigratedLegacyContactAvatars else { return }
    try performContactAvatarMigration()
  }

  func fetchAvatarData(for publicKey: Data) throws -> Data? {
    guard let key = Self.avatarKey(for: publicKey) else { return nil }
    var descriptor = FetchDescriptor<ContactAvatarRecord>(
      predicate: #Predicate { $0.publicKeyHex == key }
    )
    descriptor.fetchLimit = 1
    return try Self.normalizedAvatarData(modelContext.fetch(descriptor).first?.imageData)
  }

  func fetchAvatarDataByHex(for keys: [String]) throws -> [String: Data] {
    guard !keys.isEmpty else { return [:] }
    let records = try fetchInChunks(keys: keys) { chunk in
      let predicate = #Predicate<ContactAvatarRecord> { chunk.contains($0.publicKeyHex) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    return Dictionary(
      records.compactMap { record in
        Self.normalizedAvatarData(record.imageData).map { (record.publicKeyHex, $0) }
      },
      uniquingKeysWith: { first, _ in first }
    )
  }

  func makeContactDTO(from contact: Contact) throws -> ContactDTO {
    try ContactDTO(from: contact, avatarImageData: fetchAvatarData(for: contact.publicKey))
  }

  func makeContactDTOs(from contacts: [Contact]) throws -> [ContactDTO] {
    guard !contacts.isEmpty else { return [] }
    let keys = Array(Set(contacts.compactMap { Self.avatarKey(for: $0.publicKey) }))
    let avatarsByHex = try fetchAvatarDataByHex(for: keys)
    return contacts.map { contact in
      let avatar = Self.avatarKey(for: contact.publicKey).flatMap { avatarsByHex[$0] }
      return ContactDTO(from: contact, avatarImageData: avatar)
    }
  }

  func stageUpsertContactAvatar(publicKey: Data, imageData: Data) throws {
    guard let key = Self.avatarKey(for: publicKey) else { return }
    var descriptor = FetchDescriptor<ContactAvatarRecord>(
      predicate: #Predicate { $0.publicKeyHex == key }
    )
    descriptor.fetchLimit = 1
    if let existing = try modelContext.fetch(descriptor).first {
      existing.imageData = imageData
      existing.updatedAt = Date()
    } else {
      modelContext.insert(ContactAvatarRecord(publicKeyHex: key, imageData: imageData))
    }
  }

  func stageDeleteContactAvatar(publicKey: Data) throws {
    guard let key = Self.avatarKey(for: publicKey) else { return }
    var descriptor = FetchDescriptor<ContactAvatarRecord>(
      predicate: #Predicate { $0.publicKeyHex == key }
    )
    descriptor.fetchLimit = 1
    if let existing = try modelContext.fetch(descriptor).first {
      modelContext.delete(existing)
    }
  }

  func stageDeleteOrphanContactAvatar(publicKey: Data, excludingContactID: UUID) throws {
    guard let key = Self.avatarKey(for: publicKey) else { return }
    var recordDescriptor = FetchDescriptor<ContactAvatarRecord>(
      predicate: #Predicate { $0.publicKeyHex == key }
    )
    recordDescriptor.fetchLimit = 1
    guard let record = try modelContext.fetch(recordDescriptor).first else { return }

    let targetKey = publicKey
    let excludedID = excludingContactID
    let remainingPredicate = #Predicate<Contact> { contact in
      contact.publicKey == targetKey && contact.id != excludedID
    }
    if try modelContext.fetchCount(FetchDescriptor(predicate: remainingPredicate)) == 0 {
      modelContext.delete(record)
    }
  }

  func stageDeleteOrphanContactAvatars(publicKeys: Set<Data>, excludingRadioID: UUID) throws {
    guard !publicKeys.isEmpty else { return }
    var keyByHex: [String: Data] = [:]
    keyByHex.reserveCapacity(publicKeys.count)
    for pubKey in publicKeys {
      if let hex = Self.avatarKey(for: pubKey) {
        keyByHex[hex] = pubKey
      }
    }
    guard !keyByHex.isEmpty else { return }

    let records = try fetchInChunks(keys: Array(keyByHex.keys)) { chunk in
      let predicate = #Predicate<ContactAvatarRecord> { chunk.contains($0.publicKeyHex) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    let targetRadioID = excludingRadioID
    for record in records {
      guard let pubKey = keyByHex[record.publicKeyHex] else { continue }
      let targetKey = pubKey
      let remainingPredicate = #Predicate<Contact> { contact in
        contact.publicKey == targetKey && contact.radioID != targetRadioID
      }
      if try modelContext.fetchCount(FetchDescriptor(predicate: remainingPredicate)) == 0 {
        modelContext.delete(record)
      }
    }
  }
}
