import MC1Services
import SwiftUI

/// A packet type's color tile with its symbol.
struct LiveMapTypeTile: View {
  /// Symbol size relative to the tile.
  private static let symbolScale: CGFloat = 0.45
  /// Relative luminance at which black and white reach equal contrast: sqrt(0.0525) - 0.05.
  private static let glyphLuminanceCrossover: Float = 0.179

  /// Resolves the tile color for the current appearance and contrast setting.
  @Environment(\.self) private var environment

  let payloadType: PayloadType
  let size: CGFloat
  let cornerRadius: CGFloat

  var body: some View {
    let color = payloadType.liveMapColor
    Image(systemName: payloadType.liveMapSystemImage)
      .font(.system(size: size * Self.symbolScale, weight: .semibold))
      .foregroundStyle(Self.glyphColor(on: color.resolve(in: environment)))
      .frame(width: size, height: size)
      .background(color, in: .rect(cornerRadius: cornerRadius))
      .accessibilityHidden(true)
  }

  private static func glyphColor(on background: Color.Resolved) -> Color {
    let luminance = 0.2126 * background.linearRed + 0.7152 * background.linearGreen + 0.0722 * background.linearBlue
    return luminance > glyphLuminanceCrossover ? .black : .white
  }
}
