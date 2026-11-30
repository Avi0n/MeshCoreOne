import SwiftUI

/// A packet type's color tile with its symbol.
struct LiveMapTypeTile: View {
  /// Symbol size relative to the tile.
  private static let symbolScale: CGFloat = 0.45

  /// Resolves the tile color for the current appearance and contrast setting.
  @Environment(\.self) private var environment

  let style: LiveMapPacketStyle
  let size: CGFloat
  let cornerRadius: CGFloat

  var body: some View {
    Image(systemName: style.systemImage)
      .font(.system(size: size * Self.symbolScale, weight: .semibold))
      .foregroundStyle(LiveMapPacketStyle.glyphColor(on: style.color.resolve(in: environment)))
      .frame(width: size, height: size)
      .background(style.color, in: .rect(cornerRadius: cornerRadius))
      .accessibilityHidden(true)
  }
}
