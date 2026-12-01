import SwiftUI

/// The Live Map sheet's detents. Kept on the view model so a resize or fold keeps it.
enum LiveMapSheetDetent: Hashable {
  /// Sized to the live summary; frosted glass.
  case collapsed
  case medium
  case large

  /// Any height detent is the collapsed one; it is the only height detent offered.
  init(_ detent: PresentationDetent) {
    self = switch detent {
    case .large: .large
    case .medium: .medium
    default: .collapsed
    }
  }

  /// At medium and above the sheet is opaque and shows the feed.
  var isExpanded: Bool {
    self != .collapsed
  }

  /// Collapsed falls back to medium when the window has no room for it.
  func presentationDetent(collapsedHeight: CGFloat?) -> PresentationDetent {
    switch self {
    case .collapsed: collapsedHeight.map { .height($0) } ?? .medium
    case .medium: .medium
    case .large: .large
    }
  }
}
