import SwiftUI

struct ThemePreviewCard: View {
  let theme: Theme
  let isOwned: Bool
  let onSelect: () -> Void

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.appTheme) private var activeTheme

  var body: some View {
    Button(action: onSelect) {
      VStack(spacing: ThemeCardMetrics.labelSpacing) {
        swatchWithBadge
          .padding(ThemeCardMetrics.ringPadding)

        if dynamicTypeSize.isAccessibilitySize {
          Text(theme.localizedName)
            .font(.subheadline.weight(.medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)
        }
      }
      .accessibilityHidden(true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityHint(L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint)
  }

  private var swatchWithBadge: some View {
    ThemePaletteSwatch(theme: theme)
      .frame(width: ThemeCardMetrics.swatchSide, height: ThemeCardMetrics.swatchSide)
      .overlay(alignment: .topTrailing) {
        if !isOwned {
          Image(systemName: "lock.fill")
            .font(.system(size: ThemeCardMetrics.badgeGlyphSize, weight: .semibold))
            .frame(width: ThemeCardMetrics.badgeSide, height: ThemeCardMetrics.badgeSide)
            .background(.ultraThinMaterial, in: Circle())
            .padding(ThemeCardMetrics.badgeInset)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if isOwned {
          Image(systemName: "checkmark")
            .font(.system(size: ThemeCardMetrics.badgeGlyphSize, weight: .bold))
            .foregroundStyle(activeTheme.outgoingTextColor)
            .frame(width: ThemeCardMetrics.badgeSide, height: ThemeCardMetrics.badgeSide)
            .background(activeTheme.accentColor, in: Circle())
            .padding(ThemeCardMetrics.badgeInset)
        }
      }
  }

  private var accessibilityLabel: String {
    isOwned
      ? L10n.Settings.Support.Accessibility.ThemeCard.ownedLabel(theme.localizedName)
      : L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(theme.localizedName)
  }
}
