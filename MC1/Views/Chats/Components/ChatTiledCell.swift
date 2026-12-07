import MessagingUI
import SwiftUI

/// Adapts an existing chat bubble view into a `MessagingUI` cell.
///
/// The bubble content is produced through `CellContentHost` rather than captured
/// directly: `TiledView` freezes its cell builder at creation, so reading the host
/// on every (re)configure is what lets recycled/reconfigured cells pick up the
/// current theme, link router, and action callbacks.
struct ChatTiledCell<Item: Identifiable & Hashable & Sendable, Content: View>: TiledCellContent
  where Item.ID == UUID {
  let item: ChatTiledEntry<Item>
  let host: CellContentHost<Item, Content>

  @ViewBuilder
  func body(context: CellContext<Void>) -> some View {
    switch item {
    case let .retentionNotice(days):
      MessageRetentionNoticeView(days: days)
        .accessibilityIdentifier(ChatScrollConstants.retentionNoticeAccessibilityIdentifier)
    case let .item(row):
      host.content?(row)
    }
  }
}

/// Stable reference the cell builder closes over so `ChatTiledView` can swap in a
/// fresh content closure each render without recreating the collection view.
/// Only ever touched on the main thread (SwiftUI body and the library's main-thread
/// cell callbacks), so it needs no isolation or `Sendable` conformance.
final class CellContentHost<Item: Identifiable & Hashable & Sendable, Content: View>
  where Item.ID == UUID {
  var content: ((Item) -> Content)?
  private var cachedItems: [Item] = []
  private var cachedRetentionNoticeDays: Int?
  private var cachedEntries: [ChatTiledEntry<Item>] = []

  func displayEntries(for items: [Item], retentionNoticeDays: Int?) -> [ChatTiledEntry<Item>] {
    guard !items.isEmpty else {
      cachedItems = []
      cachedRetentionNoticeDays = nil
      cachedEntries = []
      return []
    }
    if cachedRetentionNoticeDays == retentionNoticeDays,
       cachedItems.count == items.count,
       sameContiguousStorage(cachedItems, items) {
      return cachedEntries
    }

    var entries: [ChatTiledEntry<Item>] = []
    entries.reserveCapacity(items.count + (retentionNoticeDays == nil ? 0 : 1))
    if let retentionNoticeDays {
      entries.append(.retentionNotice(days: retentionNoticeDays))
    }
    entries.append(contentsOf: items.lazy.map(ChatTiledEntry.item))
    cachedItems = items
    cachedRetentionNoticeDays = retentionNoticeDays
    cachedEntries = entries
    return entries
  }

  private func sameContiguousStorage(_ lhs: [Item], _ rhs: [Item]) -> Bool {
    lhs.withContiguousStorageIfAvailable { lhsBuffer in
      rhs.withContiguousStorageIfAvailable { rhsBuffer in
        guard let lhsBase = lhsBuffer.baseAddress, let rhsBase = rhsBuffer.baseAddress else {
          return false
        }
        return lhsBase == rhsBase
      } ?? false
    } ?? false
  }
}
