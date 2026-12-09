import SwiftUI

struct ThemeSelectionCard: View {
  let theme: Theme
  let isSelected: Bool
  let isOwned: Bool
  var isPreviewing: Bool = false
  var ringColor: Color = .accentColor
  var checkmarkForeground: Color = .white
  var isDisabled: Bool?
  let onSelect: () -> Void

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var effectiveDisabled: Bool {
    isDisabled ?? (isSelected && isOwned && !isPreviewing)
  }

  var body: some View {
    Button(action: onSelect) {
      VStack(spacing: ThemeCardMetrics.labelSpacing) {
        swatchWithBadges
          .padding(ThemeCardMetrics.ringPadding)
          .overlay(
            RoundedRectangle(cornerRadius: ThemeCardMetrics.ringCornerRadius, style: .continuous)
              .strokeBorder(isSelected ? ringColor : .clear, lineWidth: ThemeCardMetrics.ringLineWidth)
          )

        if dynamicTypeSize.isAccessibilitySize {
          Text(theme.localizedName)
            .font(.subheadline.weight(isSelected ? .semibold : .medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)
        }
      }
      .accessibilityHidden(true)
    }
    .buttonStyle(.plain)
    .disabled(effectiveDisabled)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityHint(accessibilityHint)
  }

  private var swatchWithBadges: some View {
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
        if isSelected, isOwned, !isPreviewing {
          Image(systemName: "checkmark")
            .font(.system(size: ThemeCardMetrics.badgeGlyphSize, weight: .bold))
            .foregroundStyle(checkmarkForeground)
            .frame(width: ThemeCardMetrics.badgeSide, height: ThemeCardMetrics.badgeSide)
            .background(ringColor, in: Circle())
            .padding(ThemeCardMetrics.badgeInset)
        }
      }
  }

  private var accessibilityLabel: String {
    if isSelected, !isPreviewing {
      L10n.Settings.Appearance.Accessibility.ThemeCard.selectedLabel(theme.localizedName)
    } else if isOwned {
      L10n.Settings.Appearance.Accessibility.ThemeCard.ownedLabel(theme.localizedName)
    } else {
      L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(theme.localizedName)
    }
  }

  private var accessibilityHint: String {
    if isSelected, !isPreviewing {
      ""
    } else if isOwned {
      L10n.Settings.Appearance.Accessibility.ThemeCard.ownedHint
    } else {
      L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint
    }
  }
}
