import SwiftUI

/// Shared geometry for the theme cards and swatch grids on the Support and Appearance screens.
enum ThemeCardMetrics {
  static let cornerRadius: CGFloat = 14
  static let swatchSide: CGFloat = 50
  static let ringPadding: CGFloat = 3
  static let ringCornerRadius: CGFloat = 15
  static let ringLineWidth: CGFloat = 2.5
  static let badgeSide: CGFloat = 16
  static let badgeInset: CGFloat = 4
  static let badgeGlyphSize: CGFloat = 8.5
  static let labelSpacing: CGFloat = 6

  static let compactColumnCount = 5
  static let accessibilityColumnCount = 2
  static let compactColumnSpacing: CGFloat = 6
  static let accessibilityColumnSpacing: CGFloat = 12
  static let gridRowSpacing: CGFloat = 12
  static let paletteCardCornerRadius: CGFloat = 20
  static let paletteCardHorizontalPadding: CGFloat = 12
  static let paletteCardVerticalPadding: CGFloat = 14
  static let paletteCardBorderOpacity: Double = 0.08
  static let paletteCardBorderWidth: CGFloat = 0.5
  static let gridRowInsets = EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)

  /// Layout for the "all themes unlocked" celebration that replaces the card grid once every
  /// purchasable theme is owned.
  static let allUnlockedEmojiSize: CGFloat = 56
  static let allUnlockedSpacing: CGFloat = 12
  static let allUnlockedVerticalPadding: CGFloat = 24
}
