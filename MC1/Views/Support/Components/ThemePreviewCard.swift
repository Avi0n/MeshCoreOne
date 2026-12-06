import SwiftUI

/// A single theme preview in the bundle showcase: swatch + name + locked/owned state.
struct ThemePreviewCard: View {
  let theme: Theme
  let isOwned: Bool
  let onSelect: () -> Void

  private enum Metrics {
    static let contentSpacing: CGFloat = 8
    static let badgePadding: CGFloat = 6
  }

  var body: some View {
    Button(action: onSelect) {
      VStack(spacing: Metrics.contentSpacing) {
        ZStack(alignment: .topTrailing) {
          ThemePaletteSwatch(theme: theme)
          if !isOwned {
            Image(systemName: "lock.fill")
              .font(.caption)
              .padding(Metrics.badgePadding)
              .background(.ultraThinMaterial, in: Circle())
              .padding(Metrics.badgePadding)
          }
        }
        Text(theme.localizedName)
          .font(.subheadline.weight(.medium))
          .lineLimit(1)
        if isOwned {
          HStack(spacing: ThemeCardMetrics.badgeIconSpacing) {
            Image(systemName: "checkmark")
            Text(L10n.Settings.Support.Themes.owned)
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        }
      }
      .padding(ThemeCardMetrics.contentPadding)
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityHint(L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint)
  }

  private var accessibilityLabel: String {
    isOwned
      ? L10n.Settings.Support.Accessibility.ThemeCard.ownedLabel(theme.localizedName)
      : L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(theme.localizedName)
  }
}
