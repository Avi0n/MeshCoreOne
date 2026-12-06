import MC1Services
import StoreKit
import SwiftUI

struct ThemePreviewSheet: View {
  let theme: Theme
  let onPurchaseSucceeded: () -> Void

  @Environment(\.appState) private var appState
  @Environment(\.colorScheme) private var systemColorScheme
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.purchase) private var purchase

  @State private var isPurchasing = false
  @State private var hasRetriedThisAppearance = false

  private enum Metrics {
    static let sectionSpacing: CGFloat = 16
    static let headerSpacing: CGFloat = 12
    static let headerTextSpacing: CGFloat = 2
    static let headerSwatchSide: CGFloat = 52
    static let previewPadding: CGFloat = 14
    static let previewSpacing: CGFloat = 10
    static let previewCornerRadius: CGFloat = 16
    static let previewBorderOpacity: Double = 0.16
    static let bubbleCornerRadius: CGFloat = 14
    static let bubbleHorizontalPadding: CGFloat = 12
    static let bubbleVerticalPadding: CGFloat = 8
    static let ctaSpacing: CGFloat = 8
    static let buttonMinHeight: CGFloat = 44
  }

  private var previewColorScheme: ColorScheme {
    theme.preferredColorScheme
      ?? appState.themeService.colorSchemePreference.colorScheme
      ?? systemColorScheme
  }

  private var modeLabel: String {
    theme.preferredColorScheme == nil
      ? L10n.Settings.Appearance.Preview.dualMode
      : L10n.Settings.Appearance.Preview.darkOnly
  }

  var body: some View {
    @Bindable var storeState = appState.storeState
    let displayPrice = storeState.service.product(for: StoreCatalog.Theme.bundleAll)?.displayPrice
    let isPending = storeState.pendingPurchase?.productID == StoreCatalog.Theme.bundleAll

    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
          headerView
          chatPreviewCard
        }
        .padding()
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.Localizable.Common.done) {
            dismiss()
          }
        }
      }
      .safeAreaInset(edge: .bottom) {
        footerCTA(
          storeState: storeState,
          displayPrice: displayPrice,
          isPending: isPending
        )
      }
    }
    .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium])
    .presentationDragIndicator(.visible)
    .errorAlert($storeState.errorMessage, retryAction: { Task { await storeState.service.load() } })
    .onAppear {
      storeState.reconcilePendingPurchase()
      let loadState = storeState.service.loadState
      if loadState == .idle || loadState == .failed, !hasRetriedThisAppearance {
        hasRetriedThisAppearance = true
        Task { await storeState.service.load() }
      }
    }
    .onChange(of: storeState.service.loadAttemptCount) {
      storeState.reconcileCatalogLoadError()
    }
    .onChange(of: storeState.service.ownedThemeIDs) {
      storeState.reconcilePendingPurchase()
      if !isPurchasing, appState.themeService.isAccessible(theme) {
        try? appState.themeService.setCurrent(theme)
        dismiss()
      }
    }
    .onDisappear {
      hasRetriedThisAppearance = false
      storeState.errorMessage = nil
    }
  }

  private var headerView: some View {
    HStack(spacing: Metrics.headerSpacing) {
      ThemePaletteSwatch(theme: theme)
        .frame(width: Metrics.headerSwatchSide, height: Metrics.headerSwatchSide)

      VStack(alignment: .leading, spacing: Metrics.headerTextSpacing) {
        Text(theme.localizedName)
          .font(.title3.weight(.semibold))
        Text(modeLabel)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
  }

  private var chatPreviewCard: some View {
    VStack(alignment: .leading, spacing: Metrics.previewSpacing) {
      HStack {
        Text(L10n.Settings.Appearance.Preview.sampleChannel)
          .font(.caption.weight(.semibold))
          .foregroundStyle(theme.accentColor)
        Spacer()
        Text(L10n.Settings.Appearance.Preview.badge)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }

      HStack {
        Text(L10n.Settings.Appearance.Preview.sampleIncoming)
          .font(.subheadline)
          .padding(.horizontal, Metrics.bubbleHorizontalPadding)
          .padding(.vertical, Metrics.bubbleVerticalPadding)
          .background(theme.incomingBubbleColor, in: RoundedRectangle(cornerRadius: Metrics.bubbleCornerRadius))
        Spacer(minLength: 0)
      }

      HStack {
        Spacer(minLength: 0)
        Text(L10n.Settings.Appearance.Preview.sampleOutgoing)
          .font(.subheadline)
          .foregroundStyle(theme.outgoingTextColor)
          .padding(.horizontal, Metrics.bubbleHorizontalPadding)
          .padding(.vertical, Metrics.bubbleVerticalPadding)
          .background(theme.accentColor, in: RoundedRectangle(cornerRadius: Metrics.bubbleCornerRadius))
      }
    }
    .padding(Metrics.previewPadding)
    .background(
      theme.surfaces?.canvas ?? Color(.secondarySystemGroupedBackground),
      in: RoundedRectangle(cornerRadius: Metrics.previewCornerRadius)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Metrics.previewCornerRadius)
        .strokeBorder(Color.secondary.opacity(Metrics.previewBorderOpacity))
    )
    .environment(\.colorScheme, previewColorScheme)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.Settings.Appearance.Preview.Accessibility.sampleLabel(theme.localizedName))
  }

  private func footerCTA(
    storeState: StoreState,
    displayPrice: String?,
    isPending: Bool
  ) -> some View {
    VStack(spacing: Metrics.ctaSpacing) {
      if isPurchasing {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: Metrics.buttonMinHeight)
      } else if isPending {
        Label(L10n.Settings.Support.Pending.button, systemImage: "clock.badge.questionmark")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: Metrics.buttonMinHeight)
      } else {
        Button {
          Task {
            isPurchasing = true
            defer { isPurchasing = false }
            let succeeded = await storeState.purchase(
              productID: StoreCatalog.Theme.bundleAll,
              purchase: { try await purchase($0) }
            )
            if succeeded {
              try? appState.themeService.setCurrent(theme)
              onPurchaseSucceeded()
              dismiss()
            }
          }
        } label: {
          Text(displayPrice.map {
            L10n.Settings.Appearance.Preview.unlockButton($0)
          } ?? L10n.Settings.Appearance.Preview.unlockButtonNoPrice)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding()
        }
        .liquidGlassProminentButtonStyle()
        .frame(minHeight: Metrics.buttonMinHeight)
        .disabled(displayPrice == nil)
      }

      Text(L10n.Settings.Appearance.Preview.footnote)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding()
    .background(.bar)
  }
}
