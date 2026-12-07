import SwiftUI

struct ActionsPrimaryTilesRow: View {
  struct Tile: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let action: () -> Void
  }

  private enum Metrics {
    static let tileSpacing: CGFloat = 8
    static let tileCornerRadius: CGFloat = 14
    static let tileVerticalPadding: CGFloat = 11
    static let tileHorizontalPadding: CGFloat = 6
    static let tileLabelSpacing: CGFloat = 5
    static let tileMinScaleFactor: CGFloat = 0.85
    static let highContrastBorderWidth: CGFloat = 1
    static let rowDividerLeadingInset: CGFloat = 46
  }

  let tiles: [Tile]

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  private var usesVerticalList: Bool {
    dynamicTypeSize.isAccessibilitySize || tiles.count <= 1
  }

  private var tileShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: Metrics.tileCornerRadius, style: .continuous)
  }

  var body: some View {
    if !tiles.isEmpty {
      if usesVerticalList {
        ActionsGroupedCard {
          ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
            if index > 0 {
              Divider()
                .padding(.leading, Metrics.rowDividerLeadingInset)
            }
            ActionButton(
              title: tile.title,
              icon: tile.systemImage,
              action: tile.action
            )
          }
        }
      } else {
        HStack(spacing: Metrics.tileSpacing) {
          ForEach(tiles) { tile in
            tileButton(tile)
          }
        }
      }
    }
  }

  private func tileButton(_ tile: Tile) -> some View {
    Button(action: tile.action) {
      VStack(spacing: Metrics.tileLabelSpacing) {
        Image(systemName: tile.systemImage)
          .font(.title3.weight(.medium))
          .foregroundStyle(.primary)
          .accessibilityHidden(true)
        Text(tile.title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .minimumScaleFactor(Metrics.tileMinScaleFactor)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Metrics.tileVerticalPadding)
      .padding(.horizontal, Metrics.tileHorizontalPadding)
      .background(Color(.secondarySystemGroupedBackground), in: tileShape)
      .overlay {
        if colorSchemeContrast == .increased {
          tileShape.strokeBorder(Color(.separator), lineWidth: Metrics.highContrastBorderWidth)
        }
      }
    }
    .buttonStyle(ActionsPressHighlightButtonStyle(shape: tileShape))
  }
}
