import Foundation

/// Row model fed to `MessagingUI.TiledView` so an optional leading retention
/// notice participates in the same serialized item-diff queue as messages.
enum ChatTiledEntry<Item: Identifiable & Hashable & Sendable>: Identifiable, Hashable, Sendable
  where Item.ID == UUID {
  case retentionNotice(days: Int)
  case item(Item)

  /// Deterministic RFC 4122 v4 sentinel UUID distinct from random message IDs.
  static var retentionNoticeID: UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
  }

  var id: UUID {
    switch self {
    case .retentionNotice:
      Self.retentionNoticeID
    case let .item(item):
      item.id
    }
  }
}
