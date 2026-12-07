import SwiftUI

struct ActionButton: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 13
    static let spacing: CGFloat = 11
    static let iconWidth: CGFloat = 20
  }

  let title: String
  let icon: String
  var isDestructive: Bool = false
  let action: () -> Void

  var body: some View {
    Button(role: isDestructive ? .destructive : nil, action: action) {
      HStack(spacing: Metrics.spacing) {
        Image(systemName: icon)
          .font(.body)
          .foregroundStyle(isDestructive ? .red : .primary)
          .frame(width: Metrics.iconWidth)
          .accessibilityHidden(true)

        Text(title)
          .font(.body)
          .foregroundStyle(isDestructive ? .red : .primary)

        Spacer()
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.vertical, Metrics.verticalPadding)
    }
    .buttonStyle(ActionsPressHighlightButtonStyle())
  }
}
