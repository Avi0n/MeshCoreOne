@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing
import UIKit

@Suite("Support accessibility", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct SupportAccessibilityTests {
  private static let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)

  @Test
  func `ThemeBundleCard exposes an activatable button when price is loaded and avoids button trait when pending`() async throws {
    var purchased = false
    let actionableHost = try HostedWindow(
      frame: Self.viewport,
      root: ThemeBundleCard(isPending: false, displayPrice: "$4.99", onPurchase: { purchased = true })
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.accessibilityEnabled, true)
    )
    defer { actionableHost.close() }
    actionableHost.layout()

    let actionableNodes = accessibilityNodes(in: actionableHost.window)
    let bundleButton = try #require(actionableNodes.first {
      ($0.accessibilityLabel ?? "").contains("$4.99")
    })
    #expect(bundleButton.accessibilityTraits.contains(.button))
    #expect(!bundleButton.accessibilityTraits.contains(.notEnabled))
    #expect(bundleButton.accessibilityActivate())
    try await waitUntil("bundle accessibilityActivate triggers onPurchase") { purchased }

    let pendingHost = try HostedWindow(
      frame: Self.viewport,
      root: ThemeBundleCard(isPending: true, displayPrice: "$4.99", onPurchase: {})
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.accessibilityEnabled, true)
    )
    defer { pendingHost.close() }
    pendingHost.layout()

    let pendingButtons = accessibilityNodes(in: pendingHost.window).filter {
      $0.accessibilityTraits.contains(.button)
    }
    #expect(pendingButtons.isEmpty)
  }

  @Test
  func `ContributionRow exposes an enabled activatable button with combined label`() async throws {
    var purchased = false
    let host = try HostedWindow(
      frame: Self.viewport,
      root: ContributionRow(
        displayName: "Buy Me a Coffee",
        displayPrice: "$2.99",
        requiresConfirmation: false,
        onPurchase: { purchased = true }
      )
      .environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.accessibilityEnabled, true)
    )
    defer { host.close() }
    host.layout()

    let nodes = accessibilityNodes(in: host.window)
    let tipButtons = nodes.filter { node in
      node.accessibilityTraits.contains(.button)
        && (node.accessibilityLabel ?? "").contains("Buy Me a Coffee")
        && (node.accessibilityLabel ?? "").contains("$2.99")
    }
    let tipButton = try #require(tipButtons.first)
    #expect(tipButtons.count == 1)
    #expect(!tipButton.accessibilityTraits.contains(.notEnabled))
    #expect(tipButton.accessibilityActivate())
    try await waitUntil("contribution accessibilityActivate triggers onPurchase") { purchased }
  }

  @Test
  func `locked ThemeSelectionCard exposes locked label, preview hint, and triggers selection`() async throws {
    var tapped = false
    let host = try HostedWindow(
      frame: Self.viewport,
      root: ThemeSelectionCard(
        theme: .fern,
        isSelected: false,
        isOwned: false,
        onSelect: { tapped = true }
      )
      .environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.accessibilityEnabled, true)
    )
    defer { host.close() }
    host.layout()

    let expectedLabel = L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(Theme.fern.localizedName)
    let cardButton = try #require(accessibilityNodes(in: host.window).first { node in
      node.accessibilityTraits.contains(.button) && node.accessibilityLabel == expectedLabel
    })
    #expect(cardButton.accessibilityHint == L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint)
    #expect(!cardButton.accessibilityTraits.contains(.notEnabled))
    #expect(cardButton.accessibilityActivate())
    try await waitUntil("locked ThemeSelectionCard accessibilityActivate triggers onSelect") { tapped }
  }

  @Test
  func `ThemePreviewSheet hides purchase button when Ask-to-Buy is pending`() throws {
    let appState = AppState()
    appState.storeState.pendingPurchase = PendingPurchase(
      productID: StoreCatalog.Theme.bundleAll,
      displayName: "All Themes"
    )
    let host = try HostedWindow(
      frame: Self.viewport,
      root: ThemePreviewSheet(theme: .fern, onPurchaseSucceeded: {})
        .environment(\.appState, appState)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.accessibilityEnabled, true)
    )
    defer { host.close() }
    host.layout()

    let nodes = accessibilityNodes(in: host.window)
    #expect(nodes.contains { ($0.accessibilityLabel ?? "").contains(L10n.Settings.Support.Pending.button) })
    let unlockButtons = nodes.filter { node in
      node.accessibilityTraits.contains(.button)
        && (node.accessibilityLabel ?? "").contains(L10n.Settings.Appearance.Preview.unlockButtonNoPrice)
    }
    #expect(unlockButtons.isEmpty)
  }

  @Test
  func `ThemePreviewCard exposes locked label, preview hint, and triggers selection`() async throws {
    var tapped = false
    let host = try HostedWindow(
      frame: Self.viewport,
      root: ThemePreviewCard(
        theme: .fern,
        isOwned: false,
        onSelect: { tapped = true }
      )
      .environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.accessibilityEnabled, true)
    )
    defer { host.close() }
    host.layout()

    let expectedLabel = L10n.Settings.Support.Accessibility.ThemeCard.lockedLabel(Theme.fern.localizedName)
    let cardButton = try #require(accessibilityNodes(in: host.window).first { node in
      node.accessibilityTraits.contains(.button) && node.accessibilityLabel == expectedLabel
    })
    #expect(cardButton.accessibilityHint == L10n.Settings.Appearance.Accessibility.ThemeCard.lockedHint)
    #expect(!cardButton.accessibilityTraits.contains(.notEnabled))
    #expect(cardButton.accessibilityActivate())
    try await waitUntil("ThemePreviewCard accessibilityActivate triggers onSelect") { tapped }
  }
}
