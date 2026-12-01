import CoreGraphics
@testable import MC1
import Testing

@Suite("Live Map layout mode")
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
  func `side clearances stay symmetric and reflect actual leading and trailing room`() {
    let ornamentClearance = LiveMapView.legalOrnamentClearanceWidth
    let toolboxClearance = LiveMapView.toolboxWidth
    let workspace = CGRect(x: 100, y: 0, width: 1000, height: 800)

    let centeredFit = CGRect(
      x: workspace.minX + ornamentClearance,
      y: 500,
      width: workspace.width - ornamentClearance - toolboxClearance,
      height: 300
    )
    #expect(LiveMapView.legalOrnamentsFitBesideSheet(
      layoutMode: .mapWithSheet,
      isSheetPresented: true,
      sheetFrame: centeredFit,
      workspaceFrame: workspace
    ))
    #expect(LiveMapView.toolboxFitsBesideSheet(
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
    #expect(!LiveMapView.toolboxFitsBesideSheet(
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
}
