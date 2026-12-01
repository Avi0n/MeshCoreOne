import CoreGraphics

/// When a map tool pairs its panel beside the map instead of using a bottom sheet. Map minimums
/// are shared so every tool switches at the same size; panel minimums come from each tool.
struct MapPanelLayoutPolicy {
  enum Mode: String, Equatable {
    case paired
    case mapWithSheet
  }

  /// Width for map markers, the path, and overlay controls.
  static let minimumMapWidth: CGFloat = 320

  /// Height for the map canvas and overlay controls.
  static let minimumMapHeight: CGFloat = 280

  /// Narrowest column that fits a Live Map feed row's type tile, title, and time.
  static let liveMapMinimumPanelWidth: CGFloat = 320
  static let liveMapPreferredPanelWidth: CGFloat = 380
  /// Height for the Live Map summary, histogram, and a few feed rows.
  static let liveMapMinimumPanelHeight: CGFloat = 420

  /// Before iOS 27 a regular-width sheet drops its detents and covers the map as a form sheet.
  static var defaultLiveMapPrefersSheet: Bool {
    if #available(iOS 27, *) {
      return true
    }
    return false
  }

  static func liveMap(prefersSheet: Bool = defaultLiveMapPrefersSheet) -> MapPanelLayoutPolicy {
    MapPanelLayoutPolicy(
      minimumPanelWidth: liveMapMinimumPanelWidth,
      preferredPanelWidth: liveMapPreferredPanelWidth,
      minimumPanelHeight: liveMapMinimumPanelHeight,
      prefersSheet: prefersSheet
    )
  }

  let minimumPanelWidth: CGFloat
  let preferredPanelWidth: CGFloat
  let minimumPanelHeight: CGFloat
  var prefersSheet: Bool = false

  /// Pair only when the tool allows pairing and both the panel and the map meet their minimums.
  func pairs(in size: CGSize) -> Bool {
    guard !prefersSheet else { return false }
    let canPairHorizontally = size.width >= minimumPanelWidth + Self.minimumMapWidth
    let canPairVertically = size.height >= minimumPanelHeight && size.height >= Self.minimumMapHeight
    return canPairHorizontally && canPairVertically
  }

  func mode(in size: CGSize) -> Mode {
    pairs(in: size) ? .paired : .mapWithSheet
  }

  /// A zero size keeps the tab bar visible because the workspace has not been measured.
  func hidesTabBar(in size: CGSize) -> Bool {
    guard size.width > 0, size.height > 0 else { return false }
    return !pairs(in: size)
  }

  /// Preferred width, clamped so the map always keeps `minimumMapWidth`.
  func columnWidth(in size: CGSize) -> CGFloat {
    guard size.width > 0 else { return preferredPanelWidth }
    let available = size.width - Self.minimumMapWidth
    return min(preferredPanelWidth, max(minimumPanelWidth, available))
  }
}
