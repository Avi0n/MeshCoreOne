import SwiftUI

/// Compact Back, expand-to-regular tiling, and tab-bar rules for a section
/// `NavigationSplitView`. Chats and Settings use the same recipe.
enum SectionSplitPresentation {
  enum PreferredColumnAction: Equatable {
    case none
    case clearRootSelection
  }

  /// Column changes when the host size class itself changes. Compact `.detail`
  /// left in place at regular width overlays the list on the selected detail.
  struct SizeClassPresentation: Equatable {
    var columnVisibility: NavigationSplitViewVisibility?
    var preferredColumn: NavigationSplitViewColumn?
  }

  /// Width difference below which the detail fills the split, indicating an
  /// overlaying rather than tiled sidebar.
  static let overlayWidthTolerance: CGFloat = 8

  static func tabBarVisibility(
    sizeClass: UserInterfaceSizeClass?,
    settledColumnVisibility: NavigationSplitViewVisibility,
    tabBarPlacement: TabBarPlacement?,
    hasVerticalTabBar: Bool,
    preferredColumn: NavigationSplitViewColumn,
    hasSelection: Bool,
    sectionIsSelected: Bool
  ) -> Visibility {
    // An unselected section returns automatic. The tab stays mounted, so a hidden
    // preference would hide the bar on the selected tab.
    guard sectionIsSelected else { return .automatic }
    let collapsedDetail = sizeClass == .compact
      && preferredColumn == .detail
      && hasSelection
    let isHorizontalBottomBar = tabBarPlacement == .bottomBar && !hasVerticalTabBar
    let detailOnly = isHorizontalBottomBar
      && settledColumnVisibility == .detailOnly
      && hasSelection
    return collapsedDetail || detailOnly ? .hidden : .automatic
  }

  static func isSidebarOverlaying(
    sizeClass: UserInterfaceSizeClass?,
    columnVisibility: NavigationSplitViewVisibility,
    splitWidth: CGFloat,
    detailWidth: CGFloat
  ) -> Bool {
    guard sizeClass == .regular,
          columnVisibility != .detailOnly,
          splitWidth > 0,
          detailWidth > 0 else {
      return false
    }
    return abs(splitWidth - detailWidth) <= overlayWidthTolerance
  }

  static func preferredColumnAction(
    preferredColumn: NavigationSplitViewColumn,
    sizeClass: UserInterfaceSizeClass?,
    nestedPathIsEmpty: Bool
  ) -> PreferredColumnAction {
    if preferredColumn == .sidebar, sizeClass == .compact, nestedPathIsEmpty {
      return .clearRootSelection
    }
    return .none
  }

  static func preferredColumn(
    sizeClass: UserInterfaceSizeClass?,
    hasSelection: Bool
  ) -> NavigationSplitViewColumn? {
    guard sizeClass == .compact else { return nil }
    return hasSelection ? .detail : .sidebar
  }

  static func presentationForSizeClassChange(
    from old: UserInterfaceSizeClass?,
    to new: UserInterfaceSizeClass?,
    hasSelection: Bool
  ) -> SizeClassPresentation {
    if new == .regular, old != .regular {
      return SizeClassPresentation(columnVisibility: .all, preferredColumn: .sidebar)
    }
    if new == .compact, old != .compact, hasSelection {
      return SizeClassPresentation(columnVisibility: nil, preferredColumn: .detail)
    }
    return SizeClassPresentation(columnVisibility: nil, preferredColumn: nil)
  }
}

extension View {
  /// Owns column visibility, the compact preferred column, and the Back recipe.
  /// Each section still resets its nested path and decides what a cleared root means.
  func sectionSplitState(
    columnVisibility: Binding<NavigationSplitViewVisibility>,
    preferredCompactColumn: Binding<NavigationSplitViewColumn>,
    nestedPathIsEmpty: Bool,
    hasSelection: Bool,
    onClearRootSelection: @escaping () -> Void
  ) -> some View {
    modifier(
      SectionSplitStateModifier(
        columnVisibility: columnVisibility,
        preferredCompactColumn: preferredCompactColumn,
        nestedPathIsEmpty: nestedPathIsEmpty,
        hasSelection: hasSelection,
        onClearRootSelection: onClearRootSelection
      )
    )
  }

  /// Applies tab visibility and extends the iOS 26+ container under the header.
  /// Apply the inset change to the container because ignoring safe area on NavigationSplitView crashes layout.
  @ViewBuilder
  func sectionSplitChrome(tabBarVisibility: Visibility) -> some View {
    if #available(iOS 26, *) {
      toolbarVisibility(tabBarVisibility, for: .tabBar)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    } else {
      toolbarVisibility(tabBarVisibility, for: .tabBar)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  func sectionSplitTabBarChrome(
    settledColumnVisibility: NavigationSplitViewVisibility,
    preferredColumn: NavigationSplitViewColumn,
    hasSelection: Bool,
    sectionIsSelected: Bool
  ) -> some View {
    modifier(
      SectionSplitTabBarChromeModifier(
        settledColumnVisibility: settledColumnVisibility,
        preferredColumn: preferredColumn,
        hasSelection: hasSelection,
        sectionIsSelected: sectionIsSelected
      )
    )
  }

  /// Flows up to this column's navigation bar so default-theme splits can show
  /// through the status bar the way `NavigationStack` tabs already do.
  func sectionSplitColumnChrome() -> some View {
    modifier(SectionSplitColumnChromeModifier())
  }
}

private struct SectionSplitStateModifier: ViewModifier {
  @Environment(\.horizontalSizeClass) private var sizeClass

  @Binding var columnVisibility: NavigationSplitViewVisibility
  @Binding var preferredCompactColumn: NavigationSplitViewColumn
  let nestedPathIsEmpty: Bool
  let hasSelection: Bool
  let onClearRootSelection: () -> Void

  func body(content: Content) -> some View {
    content
      .onChange(of: sizeClass) { old, new in
        applySizeClassChange(from: old, to: new)
      }
      .onChange(of: hasSelection) { _, _ in
        applySelectionColumn()
      }
      .onChange(of: preferredCompactColumn) { _, _ in
        applyPreferredColumnRecipe()
      }
      .onChange(of: nestedPathIsEmpty) { _, _ in
        applyPreferredColumnRecipe()
      }
      .task {
        if hasSelection, sizeClass == .compact {
          preferredCompactColumn = .detail
        }
      }
  }

  private func applySizeClassChange(
    from old: UserInterfaceSizeClass?,
    to new: UserInterfaceSizeClass?
  ) {
    let presentation = SectionSplitPresentation.presentationForSizeClassChange(
      from: old,
      to: new,
      hasSelection: hasSelection
    )
    if let visibility = presentation.columnVisibility {
      columnVisibility = visibility
    }
    if let column = presentation.preferredColumn {
      preferredCompactColumn = column
    }
  }

  private func applySelectionColumn() {
    if let column = SectionSplitPresentation.preferredColumn(
      sizeClass: sizeClass,
      hasSelection: hasSelection
    ) {
      preferredCompactColumn = column
    }
  }

  private func applyPreferredColumnRecipe() {
    switch SectionSplitPresentation.preferredColumnAction(
      preferredColumn: preferredCompactColumn,
      sizeClass: sizeClass,
      nestedPathIsEmpty: nestedPathIsEmpty
    ) {
    case .clearRootSelection:
      onClearRootSelection()
    case .none:
      break
    }
  }
}

private struct SectionSplitColumnChromeModifier: ViewModifier {
  @Environment(\.appTheme) private var theme

  func body(content: Content) -> some View {
    content.toolbarBackgroundVisibility(navigationBarVisibility, for: .navigationBar)
  }

  private var navigationBarVisibility: Visibility {
    if theme.surfaces?.canvas != nil { return .visible }
    return .automatic
  }
}

private struct SectionSplitTabBarChromeModifier: ViewModifier {
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.tabBarPlacement) private var tabBarPlacement

  let settledColumnVisibility: NavigationSplitViewVisibility
  let preferredColumn: NavigationSplitViewColumn
  let hasSelection: Bool
  let sectionIsSelected: Bool

  func body(content: Content) -> some View {
    if #available(iOS 27.1, *) {
      content.modifier(
        VerticalBarTabBarChromeModifier(
          sizeClass: sizeClass,
          tabBarPlacement: tabBarPlacement,
          settledColumnVisibility: settledColumnVisibility,
          preferredColumn: preferredColumn,
          hasSelection: hasSelection,
          sectionIsSelected: sectionIsSelected
        )
      )
    } else {
      content.sectionSplitChrome(tabBarVisibility: visibility(hasVerticalTabBar: false))
    }
  }

  private func visibility(hasVerticalTabBar: Bool) -> Visibility {
    SectionSplitPresentation.tabBarVisibility(
      sizeClass: sizeClass,
      settledColumnVisibility: settledColumnVisibility,
      tabBarPlacement: tabBarPlacement,
      hasVerticalTabBar: hasVerticalTabBar,
      preferredColumn: preferredColumn,
      hasSelection: hasSelection,
      sectionIsSelected: sectionIsSelected
    )
  }
}

@available(iOS 27.1, *)
private struct VerticalBarTabBarChromeModifier: ViewModifier {
  @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

  let sizeClass: UserInterfaceSizeClass?
  let tabBarPlacement: TabBarPlacement?
  let settledColumnVisibility: NavigationSplitViewVisibility
  let preferredColumn: NavigationSplitViewColumn
  let hasSelection: Bool
  let sectionIsSelected: Bool

  func body(content: Content) -> some View {
    content.sectionSplitChrome(tabBarVisibility: SectionSplitPresentation.tabBarVisibility(
      sizeClass: sizeClass,
      settledColumnVisibility: settledColumnVisibility,
      tabBarPlacement: tabBarPlacement,
      hasVerticalTabBar: toolbarVerticalEdge != nil,
      preferredColumn: preferredColumn,
      hasSelection: hasSelection,
      sectionIsSelected: sectionIsSelected
    ))
  }
}
