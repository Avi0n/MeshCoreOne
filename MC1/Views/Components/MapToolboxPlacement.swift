import SwiftUI

enum MapToolboxColumn {
  /// The vertical tab bar capsule keeps this margin from the screen edge.
  /// The home-indicator inset is taller, so the safe-area bottom sits above it.
  static let verticalTabBarScreenMargin: CGFloat = 24

  /// The vertical bar's capsule width, which its buttons are centered in.
  static let verticalBarCapsuleWidth: CGFloat = 48

  /// A toolbox centered in this width at the screen edge lines up with the bar's own buttons.
  static var verticalBarColumnWidth: CGFloat {
    verticalBarCapsuleWidth + 2 * verticalTabBarScreenMargin
  }

  /// Matches the pad `MapControlsToolbar` puts around the glass.
  static let toolbarGlassPadding: CGFloat = 16

  static let toolboxWidth = MapControlButtonMetrics.size + 2 * toolbarGlassPadding

  static var sharedTabBarBottomPadding: CGFloat {
    verticalTabBarScreenMargin - toolbarGlassPadding
  }

  /// The system's own inset stays between the toolbox and the bar. Other sides keep their pad.
  static func barFacingInset(besideBar: Bool, edge: HorizontalEdge?) -> EdgeInsets {
    guard besideBar else { return EdgeInsets() }
    let pull = -toolbarGlassPadding
    switch edge {
    case .leading:
      return EdgeInsets(top: 0, leading: pull, bottom: 0, trailing: 0)
    case .trailing:
      return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: pull)
    case nil:
      return EdgeInsets()
    }
  }

  static func alignsLeading(_ verticalBarEdge: HorizontalEdge?) -> Bool {
    verticalBarEdge == .leading
  }

  /// The vertical bar occupies this safe-area edge. `nil` keeps the toolbox inside the safe area.
  static func safeAreaEdge(_ verticalBarEdge: HorizontalEdge?) -> Edge.Set? {
    switch verticalBarEdge {
    case .leading:
      .leading
    case .trailing:
      .trailing
    case nil:
      nil
    }
  }

  static func hidesTabBar(_ verticalBarEdge: HorizontalEdge?) -> Bool {
    verticalBarEdge != nil
  }

  static func inset(on edge: HorizontalEdge?, of insets: EdgeInsets) -> CGFloat {
    switch edge {
    case .leading:
      insets.leading
    case .trailing:
      insets.trailing
    case nil:
      0
    }
  }

  enum Anchor: Equatable {
    case bottom(padding: CGFloat = 0)
    case bottomAvoiding(sheetFrame: CGRect?, fallbackPadding: CGFloat)
    case inline

    var bottomPadding: CGFloat {
      switch self {
      case let .bottom(padding): padding
      case let .bottomAvoiding(_, fallbackPadding): fallbackPadding
      case .inline: 0
      }
    }

    var pinsToBottom: Bool {
      switch self {
      case .bottom, .bottomAvoiding: true
      case .inline: false
      }
    }

    var avoidsSheet: Bool {
      if case .bottomAvoiding = self { true } else { false }
    }
  }

  /// Sheet-avoiding toolboxes stay trailing so they do not flip into a leading vertical bar
  /// beside MapLibre attribution or a leading-half book-pose sheet.
  static func effectiveVerticalBarEdge(
    _ verticalBarEdge: HorizontalEdge?,
    avoidsSheet: Bool
  ) -> HorizontalEdge? {
    avoidsSheet && verticalBarEdge == .leading ? nil : verticalBarEdge
  }

  /// Includes the trailing safe-area inset when reclaiming that column, which `ToolboxColumnSafeArea` ignores.
  static func fitsBesideSheet(
    sheetFrame: CGRect?,
    containerFrame: CGRect,
    trailingSafeAreaInset: CGFloat,
    reclaimsTrailingBar: Bool
  ) -> Bool {
    guard containerFrame.width > 0, let sheetFrame else { return false }
    let trailingEdge = reclaimsTrailingBar ? containerFrame.maxX + trailingSafeAreaInset : containerFrame.maxX
    let requiredWidth = reclaimsTrailingBar ? verticalBarColumnWidth : toolboxWidth
    return trailingEdge - sheetFrame.maxX >= requiredWidth
  }

  enum VerticalBarBehavior: Equatable {
    case replace
    case beside
  }

  /// Share the tab bar bottom only while the toolbox stays beside a visible bar at the bottom
  /// with no sheet lifting it. A preferred edge with no inset has no column.
  static func sharesTabBarBottom(
    replacesBar: Bool,
    anchor: Anchor,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat
  ) -> Bool {
    !replacesBar
      && anchor == .bottom(padding: 0)
      && verticalBarEdge != nil
      && edgeInset > 0
  }

  static func isBesideBar(
    replacesBar: Bool,
    verticalBarEdge: HorizontalEdge?,
    edgeInset: CGFloat
  ) -> Bool {
    !replacesBar && verticalBarEdge != nil && edgeInset > 0
  }

  /// Replacing the bar uses that column. Beside it, the toolbox keeps the safe area and sits on the bar's side.
  static func alignmentEdge(
    columnEdge: HorizontalEdge?,
    besideBar: Bool,
    verticalBarEdge: HorizontalEdge?
  ) -> HorizontalEdge? {
    if columnEdge != nil {
      return columnEdge
    }
    if besideBar {
      return verticalBarEdge
    }
    return nil
  }
}

/// Bottom-corner map toolbox (unless `.inline`). `.replace` moves into an unlifted vertical-bar
/// column and hides the tab bar; `.beside` or lifted `.bottom(padding:)` keeps both visible.
struct MapToolboxPlacement<Content: View>: View {
  typealias Anchor = MapToolboxColumn.Anchor
  typealias VerticalBarBehavior = MapToolboxColumn.VerticalBarBehavior

  var anchor: Anchor = .bottom()
  var verticalBar: VerticalBarBehavior = .replace
  @ViewBuilder var content: () -> Content

  var body: some View {
    if #available(iOS 27.1, *) {
      VerticalBarReader(
        anchor: anchor,
        verticalBar: verticalBar,
        content: content
      )
    } else {
      MeasuredToolbox(
        anchor: anchor,
        verticalBar: verticalBar,
        barEdge: nil,
        content: content
      )
    }
  }

  @available(iOS 27.1, *)
  private struct VerticalBarReader<Toolbox: View>: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var anchor: Anchor
    var verticalBar: VerticalBarBehavior
    @ViewBuilder var content: () -> Toolbox

    var body: some View {
      MeasuredToolbox(
        anchor: anchor,
        verticalBar: verticalBar,
        barEdge: toolbarVerticalEdge,
        content: content
      )
    }
  }
}

private struct ContainerGeometry: Equatable {
  static let zero = ContainerGeometry(globalFrame: .zero, safeAreaInsets: EdgeInsets())

  let globalFrame: CGRect
  let safeAreaInsets: EdgeInsets
}

private struct MeasuredToolbox<Content: View>: View {
  @State private var geometry = ContainerGeometry.zero

  var anchor: MapToolboxColumn.Anchor
  var verticalBar: MapToolboxColumn.VerticalBarBehavior
  var barEdge: HorizontalEdge?
  @ViewBuilder var content: () -> Content

  var body: some View {
    let effectiveBarEdge = MapToolboxColumn.effectiveVerticalBarEdge(barEdge, avoidsSheet: anchor.avoidsSheet)
    let edgeInset = MapToolboxColumn.inset(on: effectiveBarEdge, of: geometry.safeAreaInsets)
    let reclaimsTrailingBar = verticalBar == .replace && effectiveBarEdge == .trailing && edgeInset > 0
    let resolvedAnchor: MapToolboxColumn.Anchor = switch anchor {
    case .bottom, .inline:
      anchor
    case let .bottomAvoiding(sheetFrame, fallbackPadding):
      if MapToolboxColumn.fitsBesideSheet(
        sheetFrame: sheetFrame,
        containerFrame: geometry.globalFrame,
        trailingSafeAreaInset: geometry.safeAreaInsets.trailing,
        reclaimsTrailingBar: reclaimsTrailingBar
      ) {
        .bottom(padding: 0)
      } else {
        .bottom(padding: fallbackPadding)
      }
    }
    let replacesBar = verticalBar == .replace && resolvedAnchor.bottomPadding == 0
    let columnEdge: HorizontalEdge? = replacesBar ? effectiveBarEdge : nil
    let sharesTabBarBottom = MapToolboxColumn.sharesTabBarBottom(
      replacesBar: replacesBar,
      anchor: resolvedAnchor,
      verticalBarEdge: effectiveBarEdge,
      edgeInset: edgeInset
    )
    let besideBar = MapToolboxColumn.isBesideBar(
      replacesBar: replacesBar,
      verticalBarEdge: effectiveBarEdge,
      edgeInset: edgeInset
    )
    ToolboxStack(
      columnEdge: columnEdge,
      columnWidth: columnEdge != nil && edgeInset > 0 ? MapToolboxColumn.verticalBarColumnWidth : nil,
      alignmentEdge: MapToolboxColumn.alignmentEdge(
        columnEdge: columnEdge,
        besideBar: besideBar,
        verticalBarEdge: effectiveBarEdge
      ),
      besideBar: besideBar,
      sharesTabBarBottom: sharesTabBarBottom,
      anchor: resolvedAnchor,
      content: content
    )
    .onGeometryChange(for: ContainerGeometry.self) { proxy in
      ContainerGeometry(globalFrame: proxy.frame(in: .global), safeAreaInsets: proxy.safeAreaInsets)
    } action: { geometry = $0 }
  }
}

private struct ToolboxStack<Content: View>: View {
  var columnEdge: HorizontalEdge?
  /// Set while replacing the bar, to center the toolbox on the bar's buttons.
  var columnWidth: CGFloat?
  var alignmentEdge: HorizontalEdge?
  var besideBar: Bool
  var sharesTabBarBottom: Bool
  var anchor: MapToolboxColumn.Anchor
  @ViewBuilder var content: () -> Content

  var body: some View {
    Group {
      if anchor.pinsToBottom {
        VStack {
          Spacer()
          row
        }
      } else {
        row
      }
    }
    .modifier(ToolboxColumnSafeArea(edge: columnEdge))
    .modifier(
      ToolboxBottomAlignment(
        sharesTabBarBottom: sharesTabBarBottom,
        extraPadding: anchor.bottomPadding
      )
    )
    .modifier(VerticalBarTabBarHider(edge: columnEdge))
  }

  private var row: some View {
    HStack {
      if !MapToolboxColumn.alignsLeading(alignmentEdge) {
        Spacer()
      }
      if let columnWidth {
        content()
          .frame(width: columnWidth)
      } else {
        content()
          .padding(
            MapToolboxColumn.barFacingInset(
              besideBar: besideBar,
              edge: alignmentEdge
            )
          )
      }
      if MapToolboxColumn.alignsLeading(alignmentEdge) {
        Spacer()
      }
    }
  }
}

private struct ToolboxColumnSafeArea: ViewModifier {
  var edge: HorizontalEdge?

  func body(content: Content) -> some View {
    if let edge = MapToolboxColumn.safeAreaEdge(edge) {
      content.ignoresSafeArea(.container, edges: edge)
    } else {
      content
    }
  }
}

private struct ToolboxBottomAlignment: ViewModifier {
  var sharesTabBarBottom: Bool
  var extraPadding: CGFloat

  func body(content: Content) -> some View {
    if sharesTabBarBottom {
      content
        .padding(.bottom, MapToolboxColumn.sharedTabBarBottomPadding + extraPadding)
        .ignoresSafeArea(.container, edges: .bottom)
    } else {
      content.padding(.bottom, extraPadding)
    }
  }
}

private struct VerticalBarTabBarHider: ViewModifier {
  var edge: HorizontalEdge?

  func body(content: Content) -> some View {
    if MapToolboxColumn.hidesTabBar(edge) {
      content.toolbarVisibility(.hidden, for: .tabBar)
    } else {
      content
    }
  }
}
