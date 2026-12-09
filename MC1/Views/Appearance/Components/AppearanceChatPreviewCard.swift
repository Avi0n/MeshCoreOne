import SwiftUI

struct AppearanceChatPreviewCard: View {
  let theme: Theme
  let colorScheme: ColorScheme
  let isAuditioning: Bool

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  private enum Metrics {
    static let cornerRadius: CGFloat = 20
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 14
    static let messageSpacing: CGFloat = 10
    static let senderSpacing: CGFloat = 4
    static let senderLeadingPadding: CGFloat = 4
    static let bubbleCornerRadius: CGFloat = 16
    static let bubbleHorizontalPadding: CGFloat = 14
    static let bubbleVerticalPadding: CGFloat = 8
    static let badgeHorizontalPadding: CGFloat = 8
    static let badgeVerticalPadding: CGFloat = 2
    static let borderOpacity: Double = 0.12
    static let borderWidth: CGFloat = 0.5
  }

  private var senderName: String {
    L10n.Settings.Appearance.Preview.sampleSender
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Metrics.messageSpacing) {
      VStack(alignment: .leading, spacing: Metrics.senderSpacing) {
        HStack {
          Text(senderName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(theme.identityColor(forName: senderName, colorScheme: colorScheme, contrast: colorSchemeContrast))
            .padding(.leading, Metrics.senderLeadingPadding)
          Spacer(minLength: 0)
          if isAuditioning {
            Text(L10n.Settings.Appearance.Preview.badge)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(theme.outgoingTextColor)
              .padding(.horizontal, Metrics.badgeHorizontalPadding)
              .padding(.vertical, Metrics.badgeVerticalPadding)
              .background(theme.accentColor, in: Capsule())
          }
        }

        HStack {
          Text(L10n.Settings.Appearance.Preview.sampleMessage)
            .font(.subheadline)
            .padding(.horizontal, Metrics.bubbleHorizontalPadding)
            .padding(.vertical, Metrics.bubbleVerticalPadding)
            .background(
              theme.incomingBubbleColor,
              in: RoundedRectangle(cornerRadius: Metrics.bubbleCornerRadius, style: .continuous)
            )
          Spacer(minLength: 0)
        }
      }

      HStack {
        Spacer(minLength: 0)
        Text(L10n.Settings.Appearance.Preview.sampleOutgoing)
          .font(.subheadline)
          .foregroundStyle(theme.outgoingTextColor)
          .padding(.horizontal, Metrics.bubbleHorizontalPadding)
          .padding(.vertical, Metrics.bubbleVerticalPadding)
          .background(
            theme.accentColor,
            in: RoundedRectangle(cornerRadius: Metrics.bubbleCornerRadius, style: .continuous)
          )
      }
    }
    .padding(.horizontal, Metrics.horizontalPadding)
    .padding(.vertical, Metrics.verticalPadding)
    .background(
      theme.surfaces?.canvas ?? Color(.systemBackground),
      in: RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
        .strokeBorder(Color.primary.opacity(Metrics.borderOpacity), lineWidth: Metrics.borderWidth)
    )
    .environment(\.colorScheme, colorScheme)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.Settings.Appearance.Preview.Accessibility.sampleLabel(theme.localizedName))
  }
}
