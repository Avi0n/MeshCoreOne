import CoreGraphics

/// Sizes the collapsed detent. A short window drops the packet row, never the timeline, and the
/// row's last measured height is kept while hidden so hiding it cannot flip the decision.
struct LiveMapCollapsedSummary: Equatable {
  /// Spacing between the summary's rows.
  static let rowSpacing: CGFloat = 12
  /// Collapsed content taller than this share of the window offers only medium and large.
  static let windowShareLimit: CGFloat = 0.45
  /// The panel's padding above the summary.
  static let panelTopPadding: CGFloat = 16
  /// The standard margin below the summary, counting the sheet's own bottom inset.
  static let minimumBottomPadding: CGFloat = 16
  static let defaultDetentHeight: CGFloat = 220

  /// A floating sheet (iOS 26 and later) adds its bottom inset below the detent height, and the
  /// panel extends into it. An attached sheet keeps its content above the inset.
  let extendsIntoBottomInset: Bool
  /// The header and timeline.
  var topHeight: CGFloat = 0
  var packetRowHeight: CGFloat = 0
  /// The smallest bottom inset the collapsed sheet has reported. Dragging the sheet up
  /// grows the inset, so keeping the smallest ignores that growth.
  private(set) var sheetBottomInset: CGFloat?
  private var insetSheetWidth: CGFloat?

  var isMeasured: Bool {
    topHeight > 0
  }

  var fullHeight: CGFloat {
    packetRowHeight > 0 ? topHeight + Self.rowSpacing + packetRowHeight : topHeight
  }

  /// The panel's padding below its content; an attached sheet's inset already supplies some.
  var bottomPadding: CGFloat {
    extendsIntoBottomInset ? Self.minimumBottomPadding : max(0, Self.minimumBottomPadding - (sheetBottomInset ?? 0))
  }

  /// An unmeasured summary shows the row so it can be measured.
  func showsPacketRow(inWindowHeight windowHeight: CGFloat) -> Bool {
    windowHeight <= 0 || !isMeasured || fullHeight <= summaryLimit(inWindowHeight: windowHeight)
  }

  /// The collapsed detent's height, or nil when even the header and timeline would not fit.
  /// An unmeasured window offers the detent.
  func detentHeight(inWindowHeight windowHeight: CGFloat) -> CGFloat? {
    let detent = isMeasured
      ? (showsPacketRow(inWindowHeight: windowHeight) ? fullHeight : topHeight) + verticalPadding
      : Self.defaultDetentHeight
    guard windowHeight > 0 else { return detent }
    return detent <= windowHeight * Self.windowShareLimit ? detent : nil
  }

  /// A new sheet width (a fold, an unfold, a rotation) can change the inset, so it starts a fresh measurement.
  mutating func noteSheetBottomInset(_ inset: CGFloat, sheetWidth: CGFloat) {
    if sheetWidth != insetSheetWidth {
      insetSheetWidth = sheetWidth
      sheetBottomInset = nil
    }
    sheetBottomInset = min(sheetBottomInset ?? inset, inset)
  }

  /// Padding the detent height holds; a floating sheet's inset, added below the detent, covers part of the bottom.
  private var verticalPadding: CGFloat {
    Self.panelTopPadding + (extendsIntoBottomInset ? bottomPadding - (sheetBottomInset ?? 0) : bottomPadding)
  }

  private func summaryLimit(inWindowHeight windowHeight: CGFloat) -> CGFloat {
    windowHeight * Self.windowShareLimit - verticalPadding
  }
}
