import CoreGraphics

/// Presentation for the Live Map workspace. iOS 27 always uses the bottom sheet, which
/// moves around the fold on its own; earlier systems dock a column when both fit.
enum LiveMapLayoutMode: Equatable {
  case paired
  case mapWithSheet

  /// Narrowest column that fits a feed row's type tile, title, and time.
  static let minimumPanelWidth: CGFloat = 320
  static let preferredPanelWidth: CGFloat = 380
  /// Height for the live summary, histogram, and a few feed rows.
  static let minimumPanelHeight: CGFloat = 420

  static let policy = MapPanelLayoutPolicy(
    minimumPanelWidth: minimumPanelWidth,
    preferredPanelWidth: preferredPanelWidth,
    minimumPanelHeight: minimumPanelHeight,
    prefersSheet: prefersSheet
  )

  /// Before iOS 27 a regular-width sheet drops its detents and covers the map as a form sheet.
  static var prefersSheet: Bool {
    if #available(iOS 27, *) {
      return true
    }
    return false
  }

  static func preferred(in size: CGSize, prefersSheet: Bool) -> LiveMapLayoutMode {
    let resolvedPolicy = MapPanelLayoutPolicy(
      minimumPanelWidth: minimumPanelWidth,
      preferredPanelWidth: preferredPanelWidth,
      minimumPanelHeight: minimumPanelHeight,
      prefersSheet: prefersSheet
    )
    return resolvedPolicy.pairs(in: size) ? .paired : .mapWithSheet
  }
}
