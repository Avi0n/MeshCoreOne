import MC1Services
import SwiftUI

/// Full-width bundle card: the single purchase control for every theme. Shown only while the
/// user does not already own the whole set, so it never renders an "owned" state.
struct ThemeBundleCard: View {
  let isPending: Bool
  let displayPrice: String?
  let onPurchase: () async -> Void

  @Environment(\.appTheme) private var theme
  @State private var isPurchasing = false

  var body: some View {
    VStack(alignment: .center, spacing: 10) {
      VStack(alignment: .center, spacing: 4) {
        Text(L10n.Settings.Support.Bundle.title)
          .font(.headline)
        Text(L10n.Settings.Support.Bundle.subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
      .accessibilityElement(children: .combine)
      action
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .center)
    .background(theme.surfaces?.card ?? Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: ThemeCardMetrics.cornerRadius))
  }

  @ViewBuilder
  private var action: some View {
    if isPurchasing {
      ProgressView()
        .frame(maxWidth: .infinity)
    } else if isPending {
      Label(L10n.Settings.Support.Pending.button, systemImage: "clock.badge.questionmark")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
    } else {
      Button {
        Task {
          isPurchasing = true
          await onPurchase()
          isPurchasing = false
        }
      } label: {
        Text(displayPrice ?? "—")
          .font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .disabled(displayPrice == nil)
      .accessibilityLabel(displayPrice.map {
        L10n.Settings.Support.Accessibility.BundleCard.lockedLabel($0)
      } ?? L10n.Settings.Support.Accessibility.BundleCard.loadingLabel)
      .accessibilityHint(displayPrice != nil ? L10n.Settings.Support.Accessibility.BundleCard.lockedHint : "")
    }
  }
}
