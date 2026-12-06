import MC1Services
import SwiftUI

struct AppearanceView: View {
  private enum AppearanceSheet: Identifiable {
    case preview(Theme)
    case thankYou

    var id: String {
      switch self {
      case let .preview(theme): "preview-\(theme.id)"
      case .thankYou: "thankYou"
      }
    }
  }

  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var activeTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var schemeTrigger = 0
  @State private var selectionTrigger = 0
  @State private var activeSheet: AppearanceSheet?
  @State private var queuedThankYou = false

  private var themeService: ThemeService {
    appState.themeService
  }

  private var availableThemes: [Theme] {
    themeService.availableToCurrentUser()
  }

  private var columns: [GridItem] {
    dynamicTypeSize.isAccessibilitySize
      ? [GridItem(.flexible())]
      : [GridItem(.adaptive(minimum: ThemeCardMetrics.gridItemMinimum), spacing: ThemeCardMetrics.gridSpacing)]
  }

  static func shouldShowBrowseMore(available: [Theme]) -> Bool {
    available.count < ThemeRegistry.allThemes.count
  }

  var body: some View {
    List {
      schemeSection
      themesSection
      if Self.shouldShowBrowseMore(available: availableThemes) {
        AppearanceUnlockSection(theme: activeTheme)
      }
    }
    .themedCanvas(activeTheme)
    .settingsSubpageDestinations()
    .navigationTitle(L10n.Settings.Appearance.title)
    .navigationBarTitleDisplayMode(.inline)
    .sensoryFeedback(.selection, trigger: schemeTrigger)
    .sensoryFeedback(.selection, trigger: selectionTrigger)
    .sheet(item: $activeSheet, onDismiss: presentQueuedThankYou) { sheet in
      switch sheet {
      case let .preview(theme):
        ThemePreviewSheet(theme: theme) {
          queuedThankYou = true
        }
      case .thankYou:
        PurchaseThankYouSheet()
      }
    }
  }

  private var schemeSection: some View {
    Section {
      Picker(L10n.Settings.Appearance.Scheme.header, selection: schemeBinding) {
        ForEach(AppColorSchemePreference.allCases) { preference in
          Text(schemeLabel(preference)).tag(preference)
        }
      }
      .pickerStyle(.menu)
    }
    .themedRowBackground(activeTheme)
  }

  private var themesSection: some View {
    Section {
      LazyVGrid(columns: columns, spacing: ThemeCardMetrics.gridSpacing) {
        ForEach(ThemeRegistry.allThemes) { theme in
          let owned = themeService.isAccessible(theme)
          ThemeSelectionCard(
            theme: theme,
            isSelected: theme.id == activeTheme.id,
            isOwned: owned,
            onSelect: {
              if owned {
                select(theme)
              } else {
                activeSheet = .preview(theme)
              }
            }
          )
        }
      }
      .listRowInsets(ThemeCardMetrics.gridRowInsets)
      .listRowBackground(Color.clear)
    } header: {
      Text(L10n.Settings.Appearance.Themes.header)
    } footer: {
      #if !SIDELOAD
        Text(Self.shouldShowBrowseMore(available: availableThemes)
          ? L10n.Settings.Appearance.Themes.footer
          : L10n.Settings.Appearance.Themes.allUnlockedFooter)
      #endif
    }
  }

  private func presentQueuedThankYou() {
    guard queuedThankYou else { return }
    queuedThankYou = false
    activeSheet = .thankYou
  }

  private var schemeBinding: Binding<AppColorSchemePreference> {
    Binding(
      get: { themeService.colorSchemePreference },
      set: {
        themeService.setColorSchemePreference($0)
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

  private func select(_ theme: Theme) {
    // The card is gated by isAccessible; the throw path is a defensive
    // guard against a refund-driven revert landing mid-tap.
    try? themeService.setCurrent(theme)
    selectionTrigger += 1
  }
}

private struct AppearanceUnlockSection: View {
  @Environment(\.appState) private var appState
  let theme: Theme

  private var bundlePrice: String? {
    appState.storeState.service.product(for: StoreCatalog.Theme.bundleAll)?.displayPrice
  }

  var body: some View {
    Section {
      NavigationLink(value: SettingsSubpage.support) {
        HStack {
          Label {
            Text(L10n.Settings.Appearance.MoreThemes.link)
          } icon: {
            Image(systemName: "heart.fill")
              .foregroundStyle(.red)
          }
          Spacer()
          if let bundlePrice {
            Text(bundlePrice)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .themedRowBackground(theme)
  }
}
