import CoreGraphics
@testable import MC1
import Testing

@Suite("LiveMapCollapsedSummary")
struct LiveMapCollapsedSummaryTests {
  private typealias Summary = LiveMapCollapsedSummary

  private func summary(top: CGFloat = 100, packetRow: CGFloat = 60) -> Summary {
    var summary = Summary(extendsIntoBottomInset: false)
    summary.topHeight = top
    summary.packetRowHeight = packetRow
    return summary
  }

  private let width: CGFloat = 390

  /// Margin that keeps the share-limit comparison clear of rounding.
  private let rounding: CGFloat = 0.01

  /// The shortest window whose share limit holds `detent`.
  private func window(fitting detent: CGFloat) -> CGFloat {
    (detent + rounding) / Summary.windowShareLimit
  }

  @Test
  func `bottom padding is the standard margin less the sheet's own inset`() {
    var summary = summary()
    #expect(summary.bottomPadding == Summary.minimumBottomPadding)

    summary.noteSheetBottomInset(Summary.minimumBottomPadding, sheetWidth: width)
    #expect(summary.bottomPadding == 0)
  }

  @Test
  func `the smallest inset wins until the sheet width changes`() {
    var summary = summary()
    summary.noteSheetBottomInset(4, sheetWidth: width)
    summary.noteSheetBottomInset(30, sheetWidth: width)
    #expect(summary.bottomPadding == Summary.minimumBottomPadding - 4)

    summary.noteSheetBottomInset(30, sheetWidth: width * 2)
    #expect(summary.bottomPadding == 0)
  }

  @Test
  func `a floating sheet's inset counts toward the bottom margin`() {
    var summary = Summary(extendsIntoBottomInset: true)
    summary.topHeight = 100
    summary.packetRowHeight = 60
    let inset: CGFloat = 34
    summary.noteSheetBottomInset(inset, sheetWidth: width)

    #expect(summary.bottomPadding == Summary.minimumBottomPadding)
    let visibleHeight = summary.fullHeight + Summary.panelTopPadding + Summary.minimumBottomPadding
    #expect(summary.detentHeight(inWindowHeight: 0) == visibleHeight - inset)
  }

  @Test
  func `a summary that fits shows the packet row`() {
    let summary = summary()
    let detent = summary.fullHeight + Summary.panelTopPadding + summary.bottomPadding
    let windowHeight = window(fitting: detent)

    #expect(summary.showsPacketRow(inWindowHeight: windowHeight))
    #expect(summary.detentHeight(inWindowHeight: windowHeight) == detent)
  }

  @Test
  func `a short window drops the packet row and keeps the timeline`() {
    let summary = summary()
    let padding = Summary.panelTopPadding + summary.bottomPadding
    let windowHeight = window(fitting: summary.topHeight + padding)

    #expect(!summary.showsPacketRow(inWindowHeight: windowHeight))
    #expect(summary.detentHeight(inWindowHeight: windowHeight) == summary.topHeight + padding)
  }

  @Test
  func `a window too short for the timeline offers no collapsed detent`() {
    let summary = summary()
    let padding = Summary.panelTopPadding + summary.bottomPadding
    #expect(summary.detentHeight(inWindowHeight: window(fitting: summary.topHeight + padding) - 1) == nil)
  }
}
