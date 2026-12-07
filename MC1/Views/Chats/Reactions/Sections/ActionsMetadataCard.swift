import MC1Services
import SwiftUI

struct ActionsMetadataCard: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 11
    static let valueSpacing: CGFloat = 6
    static let badgeHorizontalPadding: CGFloat = 6
    static let badgeVerticalPadding: CGFloat = 2
    static let badgeCornerRadius: CGFloat = 5
    static let badgeBackgroundOpacity: Double = 0.14
  }

  let items: [MessageMetadataItem]

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  var body: some View {
    if !items.isEmpty {
      ActionsGroupedCard {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          if index > 0 {
            Divider()
              .padding(.leading, Metrics.horizontalPadding)
          }

          LabeledContent {
            HStack(spacing: Metrics.valueSpacing) {
              if let badge = item.badge {
                badgeView(badge)
              }
              Text(item.value)
                .foregroundStyle(valueColor(for: item.valueTone))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
            }
          } label: {
            if let systemImage = item.leadingSystemImage {
              Label(item.label, systemImage: systemImage)
                .foregroundStyle(.primary)
            } else {
              Text(item.label)
                .foregroundStyle(.primary)
            }
          }
          .font(.subheadline)
          .padding(.horizontal, Metrics.horizontalPadding)
          .padding(.vertical, Metrics.verticalPadding)
        }
      }
    }
  }

  private func badgeView(_ text: String) -> some View {
    let accent = Color.orange
    return Text(text)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(colorSchemeContrast == .increased ? .primary : accent)
      .padding(.horizontal, Metrics.badgeHorizontalPadding)
      .padding(.vertical, Metrics.badgeVerticalPadding)
      .background(
        colorSchemeContrast == .increased
          ? Color(.secondarySystemFill)
          : accent.opacity(Metrics.badgeBackgroundOpacity),
        in: RoundedRectangle(cornerRadius: Metrics.badgeCornerRadius, style: .continuous)
      )
  }

  private func valueColor(for tone: MessageMetadataItem.Tone) -> Color {
    switch tone {
    case .secondary:
      .secondary
    case let .signal(quality):
      quality.color
    case .positive:
      .green
    case .warning:
      .orange
    case .destructive:
      .red
    }
  }
}
