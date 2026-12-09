import MC1Services
import SwiftUI

struct AppearanceView: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var activeTheme
  @Environment(\.colorScheme) private var systemColorScheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var previewTheme: Theme?
  @State private var schemeTrigger = 0
  @State private var selectionTrigger = 0

  private enum Metrics {
    static let sectionSpacing: CGFloat = 16
    static let horizontalPadding: CGFloat = 16
    static let topPadding: CGFloat = 12
    static let bottomPadding: CGFloat = 16
    static let maxContentWidth: CGFloat = 540
    static let headerSpacerMin: CGFloat = 8
    static let headerSpacing: CGFloat = 6
    static let headerHorizontalPadding: CGFloat = 6
    static let headerDetailSpacing: CGFloat = 4
    static let headerScaleFactor: CGFloat = 0.85
    static let footerSpacing: CGFloat = 8
    static let ctaMinHeight: CGFloat = 48
    static let rowCornerRadius: CGFloat = 14
    static let rowHorizontalPadding: CGFloat = 14
    static let captionHorizontalPadding: CGFloat = 6
    static let transitionDuration: Double = 0.22
  }

  private var themeService: ThemeService {
    appState.themeService
  }

  private var availableThemes: [Theme] {
    themeService.availableToCurrentUser()
  }

  private var displayedTheme: Theme {
    previewTheme ?? activeTheme
  }

  private var isAuditioning: Bool {
    previewTheme != nil
  }

  private var isDarkOnlyTheme: Bool {
    displayedTheme.preferredColorScheme == .dark
  }

  private var displayedColorScheme: ColorScheme {
    displayedTheme.preferredColorScheme
      ?? themeService.colorSchemePreference.colorScheme
      ?? systemColorScheme
  }

  private var cardFillColor: Color {
    displayedTheme.surfaces?.card ?? Color(.secondarySystemGroupedBackground)
  }

  private var canvasColor: Color {
    displayedTheme.surfaces?.canvas ?? Color(.systemGroupedBackground)
  }

  private var columns: [GridItem] {
    let count = dynamicTypeSize.isAccessibilitySize
      ? ThemeCardMetrics.accessibilityColumnCount
      : ThemeCardMetrics.compactColumnCount
    let spacing = dynamicTypeSize.isAccessibilitySize
      ? ThemeCardMetrics.accessibilityColumnSpacing
      : ThemeCardMetrics.compactColumnSpacing
    return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
  }

  static func shouldShowBrowseMore(available: [Theme]) -> Bool {
    available.count < ThemeRegistry.allThemes.count
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
        AppearanceChatPreviewCard(
          theme: displayedTheme,
          colorScheme: displayedColorScheme,
          isAuditioning: isAuditioning
        )

        Picker(L10n.Settings.Appearance.Scheme.header, selection: displayedSchemeBinding) {
          ForEach(AppColorSchemePreference.allCases) { preference in
            Text(schemeLabel(preference)).tag(preference)
          }
        }
        .pickerStyle(.segmented)
        .disabled(isDarkOnlyTheme)

        themePaletteSection
        bottomActionSlot
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.top, Metrics.topPadding)
      .padding(.bottom, Metrics.bottomPadding)
      .frame(maxWidth: Metrics.maxContentWidth)
      .frame(maxWidth: .infinity)
    }
    .background(canvasColor.ignoresSafeArea())
    .environment(\.colorScheme, displayedColorScheme)
    .tint(displayedTheme.chromeTint)
    .animation(reduceMotion ? nil : .snappy(duration: Metrics.transitionDuration), value: displayedTheme.id)
    .settingsSubpageDestinations()
    .navigationTitle(L10n.Settings.Appearance.title)
    .navigationBarTitleDisplayMode(.inline)
    .sensoryFeedback(.selection, trigger: schemeTrigger)
    .sensoryFeedback(.selection, trigger: selectionTrigger)
    .onChange(of: appState.storeState.service.ownedThemeIDs) {
      appState.storeState.reconcilePendingPurchase()
      if let preview = previewTheme, themeService.isAccessible(preview) {
        try? themeService.setCurrent(preview)
        previewTheme = nil
      }
    }
    .onDisappear {
      previewTheme = nil
    }
  }

  private var themePaletteSection: some View {
    VStack(alignment: .leading, spacing: Metrics.headerSpacing) {
      themeHeaderRow
      LazyVGrid(columns: columns, spacing: ThemeCardMetrics.gridRowSpacing) {
        ForEach(ThemeRegistry.allThemes) { theme in
          let owned = themeService.isAccessible(theme)
          ThemeSelectionCard(
            theme: theme,
            isSelected: theme.id == displayedTheme.id,
            isOwned: owned,
            isPreviewing: isAuditioning && theme.id == displayedTheme.id,
            ringColor: displayedTheme.accentColor,
            checkmarkForeground: displayedTheme.outgoingTextColor,
            isDisabled: !isAuditioning && theme.id == activeTheme.id,
            onSelect: { handleThemeSelection(theme, owned: owned) }
          )
        }
      }
      .padding(.horizontal, ThemeCardMetrics.paletteCardHorizontalPadding)
      .padding(.vertical, ThemeCardMetrics.paletteCardVerticalPadding)
      .background(
        cardFillColor,
        in: RoundedRectangle(cornerRadius: ThemeCardMetrics.paletteCardCornerRadius, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: ThemeCardMetrics.paletteCardCornerRadius, style: .continuous)
          .strokeBorder(
            Color.primary.opacity(ThemeCardMetrics.paletteCardBorderOpacity),
            lineWidth: ThemeCardMetrics.paletteCardBorderWidth
          )
      )
    }
  }

  private var themeHeaderRow: some View {
    let descriptor = isDarkOnlyTheme
      ? L10n.Settings.Appearance.Preview.darkOnly
      : L10n.Settings.Appearance.Preview.dualMode

    return HStack(alignment: .firstTextBaseline) {
      Text(L10n.Settings.Appearance.Themes.sectionTitle)
        .font(.footnote)
        .textCase(.uppercase)
        .foregroundStyle(.secondary)
      Spacer(minLength: Metrics.headerSpacerMin)
      HStack(spacing: Metrics.headerDetailSpacing) {
        Text(displayedTheme.localizedName)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.primary)
        Text(verbatim: "·")
          .font(.footnote)
          .foregroundStyle(.secondary)
        Text(descriptor)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .minimumScaleFactor(Metrics.headerScaleFactor)
      .accessibilityElement(children: .combine)
    }
    .padding(.horizontal, Metrics.headerHorizontalPadding)
  }

  @ViewBuilder
  private var bottomActionSlot: some View {
    #if !SIDELOAD
      VStack(alignment: .leading, spacing: Metrics.footerSpacing) {
        if Self.shouldShowBrowseMore(available: availableThemes) {
          NavigationLink(value: SettingsSubpage.support) {
            HStack {
              Label {
                Text(L10n.Settings.Appearance.MoreThemes.link)
              } icon: {
                Image(systemName: "heart")
                  .foregroundStyle(.red)
              }
              Spacer()
              Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Metrics.rowHorizontalPadding)
            .frame(minHeight: Metrics.ctaMinHeight)
            .background(
              cardFillColor,
              in: RoundedRectangle(cornerRadius: Metrics.rowCornerRadius, style: .continuous)
            )
          }
          .buttonStyle(.plain)

          Text(L10n.Settings.Appearance.Themes.footer)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Metrics.captionHorizontalPadding)
        } else {
          Text(L10n.Settings.Appearance.Themes.allUnlockedFooter)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Metrics.captionHorizontalPadding)
        }
      }
    #endif
  }

  private var displayedSchemeBinding: Binding<AppColorSchemePreference> {
    Binding(
      get: { isDarkOnlyTheme ? .dark : themeService.colorSchemePreference },
      set: { newValue in
        guard !isDarkOnlyTheme else { return }
        themeService.setColorSchemePreference(newValue)
        schemeTrigger += 1
      }
    )
  }

  private func schemeLabel(_ preference: AppColorSchemePreference) -> String {
    switch preference {
    case .system: L10n.Settings.Appearance.Scheme.system
    case .light: L10n.Settings.Appearance.Scheme.light
    case .dark: L10n.Settings.Appearance.Scheme.dark
    }
  }

  private func handleThemeSelection(_ theme: Theme, owned: Bool) {
    if owned {
      previewTheme = nil
      // The card is gated by isAccessible; the throw path guards against a refund-driven revert landing mid-tap.
      try? themeService.setCurrent(theme)
    } else {
      previewTheme = theme
    }
    selectionTrigger += 1
  }
}
