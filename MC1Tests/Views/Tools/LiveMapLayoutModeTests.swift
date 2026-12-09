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
  func `compact-height landscape uses mapOnly and hides the tab bar regardless of width or prefersSheet`() {
    let phoneLandscape = CGSize(width: 726, height: 335)
    let narrowLandscape = CGSize(width: 594, height: 420)
    let seLandscape = CGSize(width: 568, height: 320)
    let duoInnerLandscape = CGSize(width: 951, height: 669)

    for prefersSheet in [true, false] {
      let policy = MapPanelLayoutPolicy.liveMap(prefersSheet: prefersSheet)
      for size in [phoneLandscape, narrowLandscape, seLandscape] {
        #expect(policy.mode(in: size, isCompactHeight: true) == .mapOnly)
        #expect(!policy.pairs(in: size, isCompactHeight: true))
        #expect(policy.hidesTabBar(in: size, isCompactHeight: true))
      }
    }

    #expect(MapPanelLayoutPolicy.liveMap(prefersSheet: true).mode(in: duoInnerLandscape, isCompactHeight: false) == .mapWithSheet)
    #expect(MapPanelLayoutPolicy.liveMap(prefersSheet: false).mode(in: duoInnerLandscape, isCompactHeight: false) == .paired)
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
    #expect(!LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapOnly,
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

  @Test
  @MainActor
  func `LiveMapView launches without a sheet in compact height`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    appState.navigation.selectedTab = AppTab.tools.rawValue
    appState.navigation.selectedTool = .liveMap

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 844, height: 390),
      root: NavigationStack {
        LiveMapView()
      }
      .environment(\.appState, appState)
    )
    defer { host.close() }
    host.controller.traitOverrides.verticalSizeClass = .compact
    host.layout()

    try await Task.sleep(for: .milliseconds(150))
    host.layout()
    #expect(host.controller.presentedViewController == nil)
  }

  @Test
  @MainActor
  func `LiveMapView dismisses panel sheet on compact-height rotation and re-presents on portrait return`() async throws {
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
    host.controller.traitOverrides.verticalSizeClass = .regular
    host.layout()

    try await waitUntil("LiveMap sheet presents in portrait") {
      host.layout()
      return host.controller.presentedViewController != nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    host.controller.traitOverrides.verticalSizeClass = .compact
    try await waitUntil("LiveMap sheet dismisses in compact-height landscape") {
      host.layout()
      return host.controller.presentedViewController == nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    host.controller.traitOverrides.verticalSizeClass = .regular
    try await waitUntil("LiveMap sheet re-presents on return to portrait") {
      host.layout()
      return host.controller.presentedViewController != nil
    }
  }

  @Test
  @MainActor
  func `LiveMapView does not present stale sheet when rotated to compact height while on another tab`() async throws {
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
    host.controller.traitOverrides.verticalSizeClass = .regular
    host.layout()

    try await waitUntil("LiveMap sheet presents in portrait") {
      host.layout()
      return host.controller.presentedViewController != nil
    }

    appState.navigation.selectedTab = AppTab.chats.rawValue
    try await waitUntil("LiveMap sheet dismisses on tab switch") {
      host.layout()
      return host.controller.presentedViewController == nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    host.controller.traitOverrides.verticalSizeClass = .compact
    host.layout()

    appState.navigation.selectedTab = AppTab.tools.rawValue
    try await Task.sleep(for: .milliseconds(150))
    host.layout()
    #expect(host.controller.presentedViewController == nil)
  }

  @Test
  @MainActor
  func `LiveMapView presents and preserves repeater detail sheet in mapOnly and across rotation`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    appState.navigation.selectedTab = AppTab.tools.rawValue
    appState.navigation.selectedTool = .liveMap

    let contact = LiveMapFixtures.contact(0x10, 0x01, "Ridge Repeater", latitude: 40.5, longitude: -104.5)
    let viewModel = LiveMapViewModel()

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 844, height: 390),
      root: NavigationStack {
        LiveMapView(viewModel: viewModel)
      }
      .environment(\.appState, appState)
    )
    defer { host.close() }
    host.controller.traitOverrides.verticalSizeClass = .compact
    host.layout()

    try await waitUntil("Initial index task settles") {
      host.layout()
      return viewModel.indexVersion > 0
    }

    viewModel.installIndex(LiveMapNodeIndex(contacts: [contact], discoveredNodes: []), radioID: nil)
    viewModel.selectedRepeaterID = contact.id

    try await waitUntil("Repeater detail sheet presents directly in mapOnly") {
      host.layout()
      return host.controller.presentedViewController != nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    host.controller.traitOverrides.verticalSizeClass = .regular
    try await waitUntil("Repeater detail stacks on panel sheet in portrait") {
      host.layout()
      return host.controller.presentedViewController?.presentedViewController != nil
    }

    host.window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    host.controller.traitOverrides.verticalSizeClass = .compact
    try await waitUntil("Repeater detail remains presented directly after rotating back to mapOnly") {
      host.layout()
      let rootPresented = host.controller.presentedViewController
      return rootPresented != nil && rootPresented?.presentedViewController == nil
    }

    viewModel.selectedRepeaterID = nil
    try await waitUntil("Clearing selectedRepeaterID dismisses repeater detail sheet") {
      host.layout()
      return host.controller.presentedViewController == nil
    }
  }
}
