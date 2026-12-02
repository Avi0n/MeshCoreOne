import CoreGraphics
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing

@Suite("Live Map layout mode", .serialized)
struct LiveMapLayoutModeTests {
  @Test
  func `prefersSheet forces mapWithSheet and hides the tab bar once measured`() {
    let regular = CGSize(width: 1024, height: 768)
    let policy = MapPanelLayoutPolicy.liveMap(prefersSheet: true)

    #expect(policy.mode(in: regular) == .mapWithSheet)
    #expect(!policy.pairs(in: regular))
    #expect(policy.hidesTabBar(in: regular))
    #expect(!policy.hidesTabBar(in: .zero))
  }

  @Test
  func `without prefersSheet, regular sizes pair and compact sizes use a sheet`() {
    let policy = MapPanelLayoutPolicy.liveMap(prefersSheet: false)
    let regular = CGSize(width: 1024, height: 768)
    let compact = CGSize(width: 390, height: 844)
    let wideShort = CGSize(width: 844, height: 390)

    #expect(policy.mode(in: regular) == .paired)
    #expect(policy.mode(in: compact) == .mapWithSheet)
    #expect(policy.mode(in: wideShort) == .mapWithSheet)
  }

  @Test
  func `compact-height wide landscape pairs at minimum panel width and hides the tab bar`() {
    let policy = MapPanelLayoutPolicy.liveMap(prefersSheet: true)
    let phoneLandscape = CGSize(width: 726, height: 335)
    let narrowLandscape = CGSize(width: 594, height: 420)
    let duoInnerLandscape = CGSize(width: 951, height: 669)

    #expect(policy.mode(in: phoneLandscape, isCompactHeight: true) == .paired)
    #expect(policy.hidesTabBar(in: phoneLandscape, isCompactHeight: true))
    #expect(
      policy.columnWidth(in: phoneLandscape, isCompactHeight: true)
        == MapPanelLayoutPolicy.liveMapMinimumPanelWidth
    )

    #expect(policy.mode(in: narrowLandscape, isCompactHeight: true) == .mapWithSheet)
    #expect(policy.mode(in: duoInnerLandscape, isCompactHeight: false) == .mapWithSheet)
  }

  @Test
  func `legal ornament clearance reflects actual leading room beside the sheet`() {
    let ornamentClearance = LiveMapView.legalOrnamentClearanceWidth
    let workspace = CGRect(x: 100, y: 0, width: 1000, height: 800)

    let centeredFit = CGRect(
      x: workspace.minX + ornamentClearance,
      y: 500,
      width: workspace.width - ornamentClearance * 2,
      height: 300
    )
    #expect(LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: true,
      sheetFrame: centeredFit,
      workspaceFrame: workspace
    ))

    let rightDockedSheet = CGRect(x: workspace.maxX - 400, y: 400, width: 400, height: 400)
    #expect(LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: true,
      sheetFrame: rightDockedSheet,
      workspaceFrame: workspace
    ))

    let tooCloseOnLeft = CGRect(x: workspace.minX + ornamentClearance - 1, y: 500, width: 400, height: 300)
    #expect(!LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: true,
      sheetFrame: tooCloseOnLeft,
      workspaceFrame: workspace
    ))
    #expect(!LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: true,
      sheetFrame: nil,
      workspaceFrame: workspace
    ))
    #expect(!LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: false,
      sheetFrame: centeredFit,
      workspaceFrame: workspace
    ))
    #expect(!LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .paired,
      isSheetPresented: true,
      sheetFrame: centeredFit,
      workspaceFrame: workspace
    ))
  }

  @Test
  @MainActor
  func `LiveMapView dismisses sheet on workspace deactivation and re-presents on return`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    appState.navigation.selectedTab = AppTab.tools.rawValue
    appState.navigation.selectedTool = .liveMap

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844),
      root: NavigationStack {
        LiveMapView()
      }
      .environment(\.appState, appState)
    )
    defer { host.close() }
    host.layout()

    try await waitUntil("LiveMap sheet presents while workspace active") {
      host.layout()
      return host.controller.presentedViewController != nil
    }

    appState.navigation.selectedTab = AppTab.chats.rawValue
    try await waitUntil("LiveMap sheet dismisses on tab switch") {
      host.layout()
      return host.controller.presentedViewController == nil
    }

    appState.navigation.selectedTab = AppTab.tools.rawValue
    try await waitUntil("LiveMap sheet re-presents when returning to tab") {
      host.layout()
      return host.controller.presentedViewController != nil
    }
  }
}
