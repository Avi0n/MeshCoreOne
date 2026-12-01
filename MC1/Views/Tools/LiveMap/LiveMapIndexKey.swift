import Foundation

/// What the Live Map node index is built from. A change to either value rebuilds it,
/// so a contact edit and a radio switch take the same path.
struct LiveMapIndexKey: Hashable {
  let radioID: UUID?
  let contactsVersion: Int
}
