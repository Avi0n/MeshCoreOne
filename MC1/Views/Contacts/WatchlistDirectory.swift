import Foundation
import MC1Services

/// Board rows and Refresh share the same display order.
enum WatchlistDirectory {
  struct Sections: Equatable {
    let repeaters: [ContactDTO]
    let companions: [ContactDTO]

    var allRows: [ContactDTO] {
      repeaters + companions
    }

    var isEmpty: Bool {
      repeaters.isEmpty && companions.isEmpty
    }
  }

  static func isEligible(_ contact: ContactDTO, selfPublicKey: Data?) -> Bool {
    guard contact.supportsWatchlist else { return false }
    if contact.typeRawValue == ContactType.chat.rawValue,
       let vContactKey = selfPublicKey.flatMap(VContactIdentity.publicKey(forSelfPublicKey:)) {
      return contact.publicKey != vContactKey
    }
    return true
  }

  static func sections(
    in contacts: [ContactDTO],
    radioID: UUID,
    selfPublicKey: Data?,
    pendingRemovalIDs: Set<UUID>
  ) -> Sections {
    var vContactKey: Data?
    var computedVKey = false
    var repeaters: [ContactDTO] = []
    var companions: [ContactDTO] = []
    for contact in contacts {
      guard contact.radioID == radioID,
            contact.isMyNode,
            !pendingRemovalIDs.contains(contact.id),
            contact.supportsWatchlist else { continue }
      switch contact.typeRawValue {
      case ContactType.repeater.rawValue:
        repeaters.append(contact)
      case ContactType.chat.rawValue:
        if !computedVKey {
          computedVKey = true
          vContactKey = selfPublicKey.flatMap(VContactIdentity.publicKey(forSelfPublicKey:))
        }
        if let vContactKey, contact.publicKey == vContactKey { continue }
        companions.append(contact)
      default:
        continue
      }
    }
    repeaters.sort(by: displayOrder)
    companions.sort(by: displayOrder)
    return Sections(repeaters: repeaters, companions: companions)
  }

  static func showsButton(
    searchText: String,
    contacts: [ContactDTO],
    radioID: UUID?,
    selfPublicKey: Data?,
    pendingRemovalIDs: Set<UUID>
  ) -> Bool {
    guard searchText.isEmpty, let radioID else { return false }
    var vContactKey: Data?
    var computedVKey = false
    return contacts.contains { contact in
      guard contact.radioID == radioID,
            !pendingRemovalIDs.contains(contact.id),
            contact.supportsWatchlist else { return false }
      if contact.typeRawValue == ContactType.chat.rawValue {
        if !computedVKey {
          computedVKey = true
          vContactKey = selfPublicKey.flatMap(VContactIdentity.publicKey(forSelfPublicKey:))
        }
        if let vContactKey, contact.publicKey == vContactKey { return false }
      }
      return true
    }
  }

  static func refreshOrder(_ lhs: ContactDTO, _ rhs: ContactDTO) -> Bool {
    let lhsIsRepeater = lhs.typeRawValue == ContactType.repeater.rawValue
    let rhsIsRepeater = rhs.typeRawValue == ContactType.repeater.rawValue
    if lhsIsRepeater != rhsIsRepeater {
      return lhsIsRepeater
    }
    return displayOrder(lhs, rhs)
  }

  static func displayOrder(_ lhs: ContactDTO, _ rhs: ContactDTO) -> Bool {
    let order = lhs.displayName.localizedCompare(rhs.displayName)
    if order == .orderedSame {
      return lhs.id.uuidString < rhs.id.uuidString
    }
    return order == .orderedAscending
  }
}
