import CoreGraphics
@testable import MC1
import SwiftUI
import Testing

@Suite("Map toolbox column")
struct MapToolboxColumnTests {
  @Test
  func `beside a visible vertical bar the toolbox shares its bottom`() {
    let shares = MapToolboxColumn.sharesTabBarBottom(
      replacesBar: false,
      anchor: .bottom(padding: 0),
      verticalBarEdge: .trailing,
      edgeInset: 72
    )
    #expect(shares)
    #expect(
      MapToolboxColumn.alignmentEdge(
        columnEdge: nil,
        besideBar: shares,
        verticalBarEdge: .trailing
      ) == .trailing
    )
  }

  @Test
  func `a leading bar keeps the toolbox on that side without taking the column`() {
    let shares = MapToolboxColumn.sharesTabBarBottom(
      replacesBar: false,
      anchor: .bottom(padding: 0),
      verticalBarEdge: .leading,
      edgeInset: 72
    )
    #expect(shares)
    #expect(MapToolboxColumn.safeAreaEdge(nil) == nil)
    #expect(
      MapToolboxColumn.alignmentEdge(
        columnEdge: nil,
        besideBar: true,
        verticalBarEdge: .leading
      ) == .leading
    )
  }

  @Test(arguments: [
    (true, MapToolboxColumn.Anchor.bottom(padding: 0), HorizontalEdge?.some(.trailing), CGFloat(72)),
    (false, .inline, HorizontalEdge?.some(.trailing), CGFloat(72)),
    (false, .bottom(padding: 0), HorizontalEdge?.none, CGFloat(72)),
    (false, .bottom(padding: 0), HorizontalEdge?.some(.trailing), CGFloat(0)),
    (false, .bottom(padding: 216), HorizontalEdge?.some(.trailing), CGFloat(72)),
  ])
  func `other placements keep the safe-area bottom`(
    replacesBar: Bool,
    anchor: MapToolboxColumn.Anchor,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat
  ) {
    #expect(
      !MapToolboxColumn.sharesTabBarBottom(
        replacesBar: replacesBar,
        anchor: anchor,
        verticalBarEdge: verticalBarEdge,
        edgeInset: edgeInset
      )
    )
  }

  @Test
  func `replacing the bar still uses its column`() {
    #expect(
      MapToolboxColumn.alignmentEdge(
        columnEdge: .trailing,
        besideBar: false,
        verticalBarEdge: .trailing
      ) == .trailing
    )
    #expect(MapToolboxColumn.hidesTabBar(.trailing))
    #expect(MapToolboxColumn.safeAreaEdge(.trailing) == .trailing)
  }

  @Test
  func `beside the bar only the pad that faces it is pulled back`() {
    let trailing = MapToolboxColumn.barFacingInset(besideBar: true, edge: .trailing)
    #expect(trailing.trailing == -MapToolboxColumn.toolbarGlassPadding)
    #expect(trailing.leading == 0)
    #expect(trailing.top == 0)
    #expect(trailing.bottom == 0)

    let leading = MapToolboxColumn.barFacingInset(besideBar: true, edge: .leading)
    #expect(leading.leading == -MapToolboxColumn.toolbarGlassPadding)
    #expect(leading.trailing == 0)

    #expect(MapToolboxColumn.barFacingInset(besideBar: false, edge: .trailing) == EdgeInsets())
  }

  @Test(arguments: [
    (false, HorizontalEdge?.some(.trailing), CGFloat(72), true),
    (true, HorizontalEdge?.some(.trailing), CGFloat(72), false),
    (false, HorizontalEdge?.none, CGFloat(72), false),
    (false, HorizontalEdge?.some(.trailing), CGFloat(0), false),
  ])
  func `a toolbox that does not replace stays beside a visible vertical bar`(
    replacesBar: Bool,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat,
    isBeside: Bool
  ) {
    #expect(
      MapToolboxColumn.isBesideBar(
        replacesBar: replacesBar,
        verticalBarEdge: verticalBarEdge,
        edgeInset: edgeInset
      ) == isBeside
    )
  }
}
