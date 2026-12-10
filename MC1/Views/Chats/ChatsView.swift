import MC1Services
import SwiftUI

struct ChatsView: View {
  private static let pendingOverlayDrainDelay: Duration = .milliseconds(100)

  @Environment(\.appState) private var appState
  @Environment(\.horizontalSizeClass) private var sizeClass

  @State private var viewModel = ChatViewModel()
  @State private var columnVisibility = NavigationSplitViewVisibility.all
  @State private var preferredCompactColumn = NavigationSplitViewColumn.sidebar
  @State private var nestedPath = NavigationPath()
  @State private var settledColumnVisibility = NavigationSplitViewVisibility.all
  @State private var splitWidth: CGFloat = 0
  @State private var detailWidth: CGFloat = 0
  @State private var isChatsVisible = false
  @State private var hasSettledAppearLayout = false
  @State private var pendingOverlayDismissal = false

  var body: some View {
    NavigationSplitView(
      columnVisibility: $columnVisibility,
      preferredCompactColumn: $preferredCompactColumn
    ) {
      ChatsContentColumn(viewModel: viewModel)
        .sectionSplitColumnChrome()
    } detail: {
      ChatsDetailStack(viewModel: viewModel, path: $nestedPath)
        .background(
          SplitTransitionSettler(
            columnVisibility: columnVisibility,
            onSettledVisibilityChange: { visibility in
              withAnimation {
                settledColumnVisibility = visibility
              }
            }
          )
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
    }
    .navigationSplitViewStyle(.balanced)
    .sectionSplitTabBarChrome(
      settledColumnVisibility: settledColumnVisibility,
      preferredColumn: preferredCompactColumn,
      hasSelection: appState.navigation.chatsSelectedRoute != nil,
      sectionIsSelected: appState.navigation.selectedTab == AppTab.chats.rawValue
    )
    .sectionSplitState(
      columnVisibility: $columnVisibility,
      preferredCompactColumn: $preferredCompactColumn,
      nestedPathIsEmpty: nestedPath.isEmpty,
      hasSelection: appState.navigation.chatsSelectedRoute != nil,
      onClearRootSelection: { appState.navigation.setChatsRoute(nil) }
    )
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { splitWidth = $0 }
    .onAppear { isChatsVisible = true }
    .onDisappear {
      isChatsVisible = false
      hasSettledAppearLayout = false
    }
    .onChange(of: appState.navigation.selectedTab) { _, newTab in
      if newTab != AppTab.chats.rawValue {
        hasSettledAppearLayout = false
      }
    }
    .onChange(of: appState.navigation.chatsSelectedRoute) { oldRoute, newRoute in
      if oldRoute != newRoute {
        nestedPath = NavigationPath()
      }
      if newRoute == nil {
        pendingOverlayDismissal = false
      }
    }
    .onChange(of: appState.navigation.chatsRootNavigationGeneration) { _, _ in
      nestedPath = NavigationPath()
      if hasSettledAppearLayout {
        dismissSidebarOverlayIfNeeded()
      } else if appState.navigation.chatsSelectedRoute != nil {
        pendingOverlayDismissal = true
      }
    }
    .task(id: isChatsVisible && appState.navigation.selectedTab == AppTab.chats.rawValue) {
      guard isChatsVisible, appState.navigation.selectedTab == AppTab.chats.rawValue else { return }
      try? await Task.sleep(for: Self.pendingOverlayDrainDelay)
      guard !Task.isCancelled, isChatsVisible, appState.navigation.selectedTab == AppTab.chats.rawValue else { return }
      hasSettledAppearLayout = true
      if pendingOverlayDismissal {
        pendingOverlayDismissal = false
        dismissSidebarOverlayIfNeeded()
      }
    }
  }

  private func dismissSidebarOverlayIfNeeded() {
    guard appState.navigation.chatsSelectedRoute != nil,
          SectionSplitPresentation.isSidebarOverlaying(
            sizeClass: sizeClass,
            columnVisibility: columnVisibility,
            splitWidth: splitWidth,
            detailWidth: detailWidth
          ) else {
      return
    }
    withAnimation {
      columnVisibility = .detailOnly
    }
  }
}

private struct ChatsDetailStack: View {
  @Environment(\.appState) private var appState

  let viewModel: ChatViewModel
  @Binding var path: NavigationPath

  var body: some View {
    let route = appState.navigation.chatsSelectedRoute
    NavigationStack(path: $path) {
      ChatsSplitDetailContent(viewModel: viewModel, route: route)
        .id(route?.conversationID)
        .sectionSplitColumnChrome()
    }
  }
}

#Preview {
  ChatsView()
    .environment(\.appState, AppState())
}
