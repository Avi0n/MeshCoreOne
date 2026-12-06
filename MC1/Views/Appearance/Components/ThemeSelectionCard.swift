import SwiftUI

/// A theme on the Appearance screen: swatch + name + (Selected badge | lock badge).
struct ThemeSelectionCard: View {
  let theme: Theme
  let isSelected: Bool
  let isOwned: Bool
  let onSelect: () -> Void

  private enum Metrics {
    static let contentSpacing: CGFloat = 8
    static let badgePadding: CGFloat = 6
    static let placeholderHeight: CGFloat = 1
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
        if isSelected {
          HStack(spacing: ThemeCardMetrics.badgeIconSpacing) {
            Image(systemName: "checkmark")
            Text(L10n.Settings.Appearance.Themes.selected)
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(.primary)
        } else {
          Color.clear.frame(height: Metrics.placeholderHeight)
        }
      }
      .padding(ThemeCardMetrics.contentPadding)
      .frame(maxWidth: .infinity)
      .overlay(
        RoundedRectangle(cornerRadius: ThemeCardMetrics.cornerRadius)
          .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: ThemeCardMetrics.selectionStrokeWidth)
      )
    }
    .buttonStyle(.plain)
    .disabled(isSelected)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityHint(accessibilityHint)
  }

  private var accessibilityLabel: String {
    if isSelected {
      L10n.Settings.Appearance.Accessibility.ThemeCard.selectedLabel(theme.localizedName)
    } else if isOwned {
      L10n.Settings.Appearance.Accessibility.ThemeCard.ownedLabel(theme.localizedName)
    } else {
      L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(theme.localizedName)
    }
  }

  private var accessibilityHint: String {
    if isSelected {
      ""
    } else if isOwned {
      L10n.Settings.Appearance.Accessibility.ThemeCard.ownedHint
    } else {
      L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint
    }
  }
}
