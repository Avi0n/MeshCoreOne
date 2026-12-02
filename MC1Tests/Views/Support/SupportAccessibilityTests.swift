@testable import MC1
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
}
