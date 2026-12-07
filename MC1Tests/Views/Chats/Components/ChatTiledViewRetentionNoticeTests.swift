@testable import MC1
import SwiftUI
import Testing
import UIKit

@Observable
@MainActor
private final class ChatTiledViewRetentionNoticeHarnessModel {
  var rows: [ChatTiledViewRetentionNoticeTests.Row]
  var isAtBottom = true
  var unreadCount = 0
  var retentionNoticeDays: Int?

  init(rows: [ChatTiledViewRetentionNoticeTests.Row], retentionNoticeDays: Int? = nil) {
    self.rows = rows
    self.retentionNoticeDays = retentionNoticeDays
  }
}

@Suite("ChatTiledView retention notice", .serialized)
@MainActor
struct ChatTiledViewRetentionNoticeTests {
  struct Row: Identifiable, Hashable {
    let id: UUID
    let index: Int
  }

  private struct RowCell: View {
    let item: Row
    var body: some View {
      Color.blue.frame(height: Harness.rowHeight)
    }
  }

  private struct Harness: View {
    @Bindable var model: ChatTiledViewRetentionNoticeHarnessModel

    var body: some View {
      ChatTiledView(
        items: model.rows,
        cellContent: { RowCell(item: $0) },
        isAtBottom: $model.isAtBottom,
        unreadCount: $model.unreadCount,
        retentionNoticeDays: model.retentionNoticeDays
      )
      .ignoresSafeArea()
    }

    static let rowHeight: CGFloat = 44
  }

  private static let viewportFrame = CGRect(x: 0, y: 0, width: 390, height: 600)
  private static let collectionWaitTimeout: Duration = .seconds(5)
  private static let pollInterval: Duration = .milliseconds(50)
  private static let afterUpdateSettle: Duration = .milliseconds(300)
  private static let stayPutSlop: CGFloat = 1

  private func makeRows(range: Range<Int>) -> [Row] {
    range.map { Row(id: UUID(), index: $0) }
  }

  private func findCollectionView(in view: UIView) -> UICollectionView? {
    if let collectionView = view as? UICollectionView { return collectionView }
    for subview in view.subviews {
      if let found = findCollectionView(in: subview) { return found }
    }
    return nil
  }

  private func waitForCollectionView(
    in window: UIWindow,
    itemCount: Int,
    timeout: Duration = collectionWaitTimeout
  ) async throws -> (collectionView: UICollectionView, messagesSection: Int)? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      try await Task.sleep(for: Self.pollInterval)
      guard let collectionView = findCollectionView(in: window) else { continue }
      for section in 0..<collectionView.numberOfSections
        where collectionView.numberOfItems(inSection: section) == itemCount {
        if itemCount == 0 || collectionView.contentSize.height > 0 {
          return (collectionView, section)
        }
      }
    }
    return nil
  }

  private func rowScreenMinY(
    _ found: (collectionView: UICollectionView, messagesSection: Int),
    at itemIndex: Int
  ) throws -> CGFloat {
    let attributes = try #require(found.collectionView.layoutAttributesForItem(
      at: IndexPath(item: itemIndex, section: found.messagesSection)
    ))
    return attributes.frame.minY - found.collectionView.contentOffset.y
  }

  @Test
  func `simultaneous prepend and retention notice activation serialize cleanly and preserve anchor`() async throws {
    let initialRows = makeRows(range: 50..<100)
    let anchorRow = initialRows[0]
    let model = ChatTiledViewRetentionNoticeHarnessModel(rows: initialRows, retentionNoticeDays: nil)
    let host = try HostedWindow(frame: Self.viewportFrame, root: Harness(model: model))
    defer { host.close() }
    host.layout()

    let initialFound = try #require(await waitForCollectionView(in: host.window, itemCount: 50))
    let firstAttributes = try #require(initialFound.collectionView.layoutAttributesForItem(
      at: IndexPath(item: 0, section: initialFound.messagesSection)
    ))
    initialFound.collectionView.setContentOffset(CGPoint(x: 0, y: firstAttributes.frame.minY), animated: false)
    host.window.layoutIfNeeded()
    try await Task.sleep(for: Self.afterUpdateSettle)

    let beforeMinY = try rowScreenMinY(initialFound, at: 0)
    let olderRows = makeRows(range: 0..<50)
    model.rows.insert(contentsOf: olderRows, at: 0)
    model.retentionNoticeDays = 7

    let afterPrependFound = try #require(await waitForCollectionView(in: host.window, itemCount: 101))
    try await Task.sleep(for: Self.afterUpdateSettle)

    let anchorIndex = try #require(model.rows.firstIndex(where: { $0.id == anchorRow.id }))
    let afterPrependMinY = try rowScreenMinY(afterPrependFound, at: anchorIndex + 1)
    #expect(abs(afterPrependMinY - beforeMinY) < Self.stayPutSlop)
  }

  @Test
  func `retention notice duration change and removal update tiled items`() async throws {
    let model = ChatTiledViewRetentionNoticeHarnessModel(rows: makeRows(range: 0..<50), retentionNoticeDays: 7)
    let host = try HostedWindow(frame: Self.viewportFrame, root: Harness(model: model))
    defer { host.close() }
    host.layout()

    _ = try #require(await waitForCollectionView(in: host.window, itemCount: 51))
    try await Task.sleep(for: Self.afterUpdateSettle)

    model.retentionNoticeDays = 30
    try await Task.sleep(for: Self.afterUpdateSettle)
    let afterDurationUpdate = try #require(await waitForCollectionView(in: host.window, itemCount: 51))
    #expect(afterDurationUpdate.collectionView.numberOfItems(inSection: afterDurationUpdate.messagesSection) == 51)

    model.retentionNoticeDays = nil
    let afterRemoval = try #require(await waitForCollectionView(in: host.window, itemCount: 50))
    try await Task.sleep(for: Self.afterUpdateSettle)
    #expect(afterRemoval.collectionView.numberOfItems(inSection: afterRemoval.messagesSection) == 50)
  }

  @Test
  func `empty items with active retention notice renders zero tiled items`() async throws {
    let model = ChatTiledViewRetentionNoticeHarnessModel(rows: [], retentionNoticeDays: 7)
    let host = try HostedWindow(frame: Self.viewportFrame, root: Harness(model: model))
    defer { host.close() }
    host.layout()

    let found = try #require(await waitForCollectionView(in: host.window, itemCount: 0))
    #expect(found.collectionView.numberOfItems(inSection: found.messagesSection) == 0)
  }
}
