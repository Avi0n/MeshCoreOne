import SwiftUI

private enum ActionsGroupedCardMetrics {
  static let cornerRadius: CGFloat = 15
  static let highContrastBorderWidth: CGFloat = 1
}

struct ActionsGroupedCard<Content: View>: View {
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @ViewBuilder let content: () -> Content

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: ActionsGroupedCardMetrics.cornerRadius, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemGroupedBackground), in: shape)
    .clipShape(shape)
    .overlay {
      if colorSchemeContrast == .increased {
        shape.strokeBorder(Color(.separator), lineWidth: ActionsGroupedCardMetrics.highContrastBorderWidth)
      }
    }
  }
}
