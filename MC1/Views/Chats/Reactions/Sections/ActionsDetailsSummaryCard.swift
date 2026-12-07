import MC1Services
import SwiftUI

struct ActionsDetailsSummaryCard: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 12
    static let leadingSpacing: CGFloat = 12
    static let stackSpacing: CGFloat = 2
    static let subtitleSpacing: CGFloat = 6
    static let signalDotSize: CGFloat = 7
    static let iconWidth: CGFloat = 20
  }

  let summary: MessageDetailsSummary
  let onTap: () -> Void

  var body: some View {
    ActionsGroupedCard {
      Button(action: onTap) {
        HStack(spacing: Metrics.leadingSpacing) {
          Image(systemName: summary.systemImage)
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
            .frame(width: Metrics.iconWidth)
            .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: Metrics.stackSpacing) {
            Text(summary.title)
              .font(.body)
              .foregroundStyle(.primary)

            HStack(spacing: Metrics.subtitleSpacing) {
              if let signalQuality = summary.signalQuality {
                Circle()
                  .fill(signalQuality.color)
                  .frame(width: Metrics.signalDotSize, height: Metrics.signalDotSize)
                  .accessibilityHidden(true)
              }
              Text(summary.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            }
          }

          Spacer(minLength: Metrics.leadingSpacing)

          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, Metrics.horizontalPadding)
        .padding(.vertical, Metrics.verticalPadding)
      }
      .buttonStyle(ActionsPressHighlightButtonStyle())
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
    }
  }
}
