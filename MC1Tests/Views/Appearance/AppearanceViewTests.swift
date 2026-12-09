@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing
import UIKit

@Suite("Appearance view", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct AppearanceViewTests {
  private static let viewport = CGRect(x: 0, y: 0, width: 393, height: 852)
  private let preferences = IsolatedUserDefaults()

  private var defaults: UserDefaults {
    preferences.defaults
  }

  private struct HostView: View {
    let appState: AppState

    var body: some View {
      NavigationStack {
        AppearanceView()
      }
      .environment(\.appState, appState)
      .environment(\.appTheme, appState.themeService.current)
      .environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.accessibilityEnabled, true)
    }
  }

  @Test
  func `auditioning a locked theme updates the preview without changing the active theme, keeps the Unlock All Themes row, and tapping default exits audition`() async throws {
    let appState = AppState(defaults: defaults)
    defer { appState.shutdown() }

    let host = try HostedWindow(frame: Self.viewport, root: HostView(appState: appState))
    defer { host.close() }
    host.layout()

    let lockedLabel = L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(Theme.fern.localizedName)
    let fernButton = try #require(accessibilityNodes(in: host.window).first {
      $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == lockedLabel
    })
    #expect(fernButton.accessibilityActivate())

    let fernPreviewLabel = L10n.Settings.Appearance.Preview.Accessibility.sampleLabel(Theme.fern.localizedName)
    try await waitUntil("preview updates to Fern while keeping Unlock All Themes row") {
      host.layout()
      let nodes = accessibilityNodes(in: host.window)
      return nodes.contains { $0.accessibilityLabel == fernPreviewLabel }
        && nodes.contains { ($0.accessibilityLabel ?? "").contains(L10n.Settings.Appearance.MoreThemes.link) }
    }

    #expect(appState.themeService.current.id == Theme.default.id)

    let defaultOwnedLabel = L10n.Settings.Appearance.Accessibility.ThemeCard.ownedLabel(Theme.default.localizedName)
    let defaultButton = try #require(accessibilityNodes(in: host.window).first {
      $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == defaultOwnedLabel
    })
    #expect(defaultButton.accessibilityActivate())

    let defaultPreviewLabel = L10n.Settings.Appearance.Preview.Accessibility.sampleLabel(Theme.default.localizedName)
    try await waitUntil("tapping default exits audition") {
      host.layout()
      return accessibilityNodes(in: host.window).contains {
        $0.accessibilityLabel == defaultPreviewLabel
      }
    }
  }

  @Test
  func `selecting a dark-only theme disables the color scheme picker and displays dark-only metadata`() async throws {
    let appState = AppState(defaults: defaults)
    defer { appState.shutdown() }

    let host = try HostedWindow(frame: Self.viewport, root: HostView(appState: appState))
    defer { host.close() }
    host.layout()

    let emberLockedLabel = L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(Theme.ember.localizedName)
    let emberButton = try #require(accessibilityNodes(in: host.window).first {
      $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == emberLockedLabel
    })
    #expect(emberButton.accessibilityActivate())

    try await waitUntil("dark-only metadata appears and scheme picker is disabled") {
      host.layout()
      let nodes = accessibilityNodes(in: host.window)
      let hasDarkOnlyHeader = nodes.contains {
        ($0.accessibilityLabel ?? "").contains(L10n.Settings.Appearance.Preview.darkOnly)
      }
      let systemSegment = nodes.first {
        $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == L10n.Settings.Appearance.Scheme.system
      }
      let lightSegment = nodes.first {
        $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == L10n.Settings.Appearance.Scheme.light
      }
      return hasDarkOnlyHeader
        && (systemSegment?.accessibilityTraits.contains(.notEnabled) ?? false)
        && (lightSegment?.accessibilityTraits.contains(.notEnabled) ?? false)
    }
  }
}
