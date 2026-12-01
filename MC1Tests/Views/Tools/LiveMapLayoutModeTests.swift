import CoreGraphics
@testable import MC1
import Testing

@Suite("Live Map layout mode")
struct LiveMapLayoutModeTests {
  @Test
  func `prefersSheet forces mapWithSheet and hides the tab bar once measured`() {
    let regular = CGSize(width: 1024, height: 768)
    let policy = MapPanelLayoutPolicy(
      minimumPanelWidth: LiveMapLayoutMode.minimumPanelWidth,
      preferredPanelWidth: LiveMapLayoutMode.preferredPanelWidth,
      minimumPanelHeight: LiveMapLayoutMode.minimumPanelHeight,
      prefersSheet: true
    )

    #expect(LiveMapLayoutMode.preferred(in: regular, prefersSheet: true) == .mapWithSheet)
    #expect(!policy.pairs(in: regular))
    #expect(policy.hidesTabBar(in: regular))
    #expect(!policy.hidesTabBar(in: .zero))
  }

  @Test
  func `without prefersSheet, regular sizes pair and compact sizes use a sheet`() {
    let regular = CGSize(width: 1024, height: 768)
    let compact = CGSize(width: 390, height: 844)
    let wideShort = CGSize(width: 844, height: 390)

    #expect(LiveMapLayoutMode.preferred(in: regular, prefersSheet: false) == .paired)
    #expect(LiveMapLayoutMode.preferred(in: compact, prefersSheet: false) == .mapWithSheet)
    #expect(LiveMapLayoutMode.preferred(in: wideShort, prefersSheet: false) == .mapWithSheet)
  }
}
