import CoreGraphics
@testable import MC1
import SwiftUI
import Testing

@Suite("Line of Sight workspace", .serialized)
struct LineOfSightWorkspaceTests {
  @Test
  func `compact phone size uses map with sheet`() {
    #expect(
      LineOfSightLayoutMode.preferred(in: CGSize(width: 390, height: 844)) == .mapWithSheet
    )
  }

  @Test
  func `regular iPad size pairs analysis and map`() {
    #expect(
      LineOfSightLayoutMode.preferred(in: CGSize(width: 1024, height: 768)) == .paired
    )
  }

  @Test
  func `wide but short landscape does not pair`() {
    #expect(
      LineOfSightLayoutMode.preferred(in: CGSize(width: 844, height: 390)) == .mapWithSheet
    )
  }

  @Test
  func `regular iPad analysis column uses the preferred width`() {
    #expect(
      LineOfSightLayoutMode.analysisColumnWidth(in: CGSize(width: 1024, height: 768))
        == LineOfSightLayoutMode.preferredAnalysisWidth
    )
  }

  @Test
  func `analysis column never steals the map minimum`() {
    let tight = CGSize(
      width: LineOfSightLayoutMode.minimumAnalysisWidth
        + LineOfSightLayoutMode.minimumMapWidth,
      height: 768
    )
    #expect(LineOfSightLayoutMode.preferred(in: tight) == .paired)
    #expect(
      LineOfSightLayoutMode.analysisColumnWidth(in: tight)
        == LineOfSightLayoutMode.minimumAnalysisWidth
    )
  }

  @Test
  func `unmeasured layout keeps the tab bar`() {
    #expect(!LineOfSightLayoutMode.hidesTabBar(in: .zero))
  }

  @Test
  func `compact overlay padding is the map/sheet overlap plus sheet gap`() {
    #expect(LineOfSightMapOverlayPadding.amount(overlayMaxY: 800, sheetMinY: 600) == 196)
  }

  @Test
  func `compact overlay padding falls back before frames exist`() {
    #expect(LineOfSightMapOverlayPadding.amount(overlayMaxY: 0, sheetMinY: 0) == 220)
    #expect(LineOfSightMapOverlayPadding.amount(overlayMaxY: 800, sheetMinY: 900) == 220)
  }

  @Test
  @MainActor
  func `LineOfSightView dismisses sheet on tab switch and stays dismissed across inactive resize`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    appState.navigation.selectedTab = AppTab.tools.rawValue
    appState.navigation.selectedTool = .lineOfSight

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844),
      root: NavigationStack {
        LineOfSightView()
      }
      .environment(\.appState, appState)
    )
    defer { host.close() }
    host.layout()

    try await waitUntil("LineOfSight sheet presents while workspace active") {
      host.layout()
      return host.controller.presentedViewController != nil
    }

    appState.navigation.selectedTab = AppTab.chats.rawValue
    try await waitUntil("LineOfSight sheet dismisses on tab switch") {
      host.layout()
      return host.controller.presentedViewController == nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 410, height: 844)
    host.layout()
    try await Task.sleep(for: .milliseconds(50))
    #expect(host.controller.presentedViewController == nil)

    appState.navigation.selectedTab = AppTab.tools.rawValue
    try await waitUntil("LineOfSight sheet re-presents when returning to tab") {
      host.layout()
      return host.controller.presentedViewController != nil
    }
  }
}
