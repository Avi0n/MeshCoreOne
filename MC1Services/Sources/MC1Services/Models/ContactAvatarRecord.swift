import Foundation
import SwiftData

/// Shared profile photo keyed by a contact's canonical lowercase hex public key.
/// Internal to PersistenceStore; bytes cross the actor boundary via `ContactDTO.avatarImageData`.
@Model
final class ContactAvatarRecord {
  @Attribute(.unique)
  var publicKeyHex: String

  @Attribute(.externalStorage)
  var imageData: Data

  var updatedAt: Date

  init(publicKeyHex: String, imageData: Data, updatedAt: Date = Date()) {
    self.publicKeyHex = publicKeyHex
    self.imageData = imageData
    self.updatedAt = updatedAt
  }
}
