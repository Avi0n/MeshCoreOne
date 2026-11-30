import CoreGraphics
@testable import MC1
import SwiftUI
import Testing

@Suite("Map toolbox column")
struct MapToolboxColumnTests {
  @Test
  func `beside a visible vertical bar the toolbox shares its bottom`() {
    let shares = MapToolboxColumn.sharesTabBarBottom(
      followsVerticalBar: false,
      pinsToBottom: true,
      bottomPadding: 0,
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
      followsVerticalBar: false,
      pinsToBottom: true,
      bottomPadding: 0,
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
    (true, true, CGFloat(0), HorizontalEdge?.some(.trailing), CGFloat(72)),
    (false, false, CGFloat(0), HorizontalEdge?.some(.trailing), CGFloat(72)),
    (false, true, CGFloat(0), HorizontalEdge?.none, CGFloat(72)),
    (false, true, CGFloat(0), HorizontalEdge?.some(.trailing), CGFloat(0)),
    (false, true, CGFloat(216), HorizontalEdge?.some(.trailing), CGFloat(72)),
  ])
  func `other placements keep the safe-area bottom`(
    followsVerticalBar: Bool,
    pinsToBottom: Bool,
    bottomPadding: CGFloat,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat
  ) {
    #expect(
      !MapToolboxColumn.sharesTabBarBottom(
        followsVerticalBar: followsVerticalBar,
        pinsToBottom: pinsToBottom,
        bottomPadding: bottomPadding,
        verticalBarEdge: verticalBarEdge,
        edgeInset: edgeInset
      )
    )
  }

  @Test
  func `following the bar still uses its column`() {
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
    (true, false, HorizontalEdge?.some(.trailing), CGFloat(72), true),
    (false, false, HorizontalEdge?.some(.trailing), CGFloat(72), false),
    (true, true, HorizontalEdge?.some(.trailing), CGFloat(72), false),
    (true, false, HorizontalEdge?.none, CGFloat(72), false),
    (true, false, HorizontalEdge?.some(.trailing), CGFloat(0), false),
  ])
  func `an opted-in toolbox hugs only a visible bar it does not follow`(
    hugsVerticalBar: Bool,
    followsVerticalBar: Bool,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat,
    hugs: Bool
  ) {
    #expect(
      MapToolboxColumn.hugsBar(
        hugsVerticalBar: hugsVerticalBar,
        followsVerticalBar: followsVerticalBar,
        verticalBarEdge: verticalBarEdge,
        edgeInset: edgeInset
      ) == hugs
    )
  }
}
