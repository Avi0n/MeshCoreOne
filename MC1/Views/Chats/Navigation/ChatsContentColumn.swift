import MC1Services
import SwiftUI

/// Conversation list for the Chats split. Search, filter, and sheet state live
/// here so they survive column collapse. Selection is `chatsSelectedRoute`.
struct ChatsContentColumn: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let viewModel: ChatViewModel

  @State private var searchText = ""
  @State private var selectedFilter: ChatFilter = .all
  @State private var showingNewChat = false
  @State private var showingChannelOptions = false

  @State private var roomToAuthenticate: RemoteNodeSessionDTO?
  @State private var roomToDelete: RemoteNodeSessionDTO?
  @State private var showRoomDeleteAlert = false
  @State private var showChannelDeleteFailed = false
  @State private var channelDeleteFailure: ChatConversationActions.Failure?
  @State private var newChatContact: ContactDTO?
  @State private var newChannel: ChannelDTO?
  @State private var globalSearchState = GlobalChatSearchState()
  @State private var hitResolutionTask: Task<Void, Never>?

  private var filteredPinned: [Conversation] {
    viewModel.pinnedConversations.filtered(by: selectedFilter, searchText: searchText)
  }

  private var filteredOthers: [Conversation] {
    viewModel.unpinnedConversations.filtered(by: selectedFilter, searchText: searchText)
  }

  private var emptyStateMessage: (title: String, description: String, systemImage: String) {
    switch selectedFilter {
    case .all:
      (L10n.Chats.Chats.EmptyState.NoConversations.title, L10n.Chats.Chats.EmptyState.NoConversations.description, "message")
    case .unread:
      (L10n.Chats.Chats.EmptyState.NoUnread.title, L10n.Chats.Chats.EmptyState.NoUnread.description, "checkmark.circle")
    case .directMessages:
      (L10n.Chats.Chats.EmptyState.NoDirectMessages.title, L10n.Chats.Chats.EmptyState.NoDirectMessages.description, "person")
    case .channels:
      (L10n.Chats.Chats.EmptyState.NoChannels.title, L10n.Chats.Chats.EmptyState.NoChannels.description, "number")
    case .rooms:
      (L10n.Chats.Chats.EmptyState.NoRooms.title, L10n.Chats.Chats.EmptyState.NoRooms.description, "door.left.hand.open")
    }
  }

  private var actions: ChatListActions {
    ChatListActions(
      viewModel: viewModel,
      appState: appState,
      roomToDelete: $roomToDelete,
      showRoomDeleteAlert: $showRoomDeleteAlert,
      channelDeleteFailure: $channelDeleteFailure,
      showChannelDeleteFailed: $showChannelDeleteFailed,
      roomToAuthenticate: $roomToAuthenticate,
      clearNavigationIfActive: clearNavigationIfActive
    )
  }

  var body: some View {
    ChatsSplitSidebarContent(
      viewModel: viewModel,
      filteredPinned: filteredPinned,
      filteredOthers: filteredOthers,
      emptyStateMessage: emptyStateMessage,
      hasLoadedOnce: viewModel.hasLoadedOnce,
      selectedRoute: appState.navigation.chatsSelectedRoute,
      selectedFilter: $selectedFilter,
      searchText: $searchText,
      showingNewChat: $showingNewChat,
      showingChannelOptions: $showingChannelOptions,
      onSelect: { navigate(to: $0) },
      onDeleteConversation: actions.handleDeleteConversation,
      onAnnounceOfflineStateIfNeeded: actions.announceOfflineStateIfNeeded,
      globalSearchState: globalSearchState,
      onSelectMessageHit: handleSelectMessageHit
    )
    .task {
      globalSearchState.configure(
        dataStore: { appState.offlineDataStore },
        currentRadioID: { appState.currentRadioID }
      )
      if !searchText.isEmpty {
        globalSearchState.updateSearch(queryText: searchText, filter: selectedFilter)
      }
      if let route = appState.navigation.chatsSelectedRoute {
        prefetch(route)
      }
      actions.consumePendingRoomAuthentication()
    }
    .onChange(of: searchText) { _, newValue in
      if !newValue.isEmpty, selectedFilter == .unread {
        selectedFilter = .all
      } else {
        globalSearchState.updateSearch(queryText: newValue, filter: selectedFilter)
      }
    }
    .onChange(of: selectedFilter) { _, newFilter in
      if !searchText.isEmpty {
        globalSearchState.updateSearch(queryText: searchText, filter: newFilter)
      }
    }
    .onChange(of: appState.navigation.pendingRoomAuthentication) { _, _ in
      actions.consumePendingRoomAuthentication()
    }
    .onChange(of: appState.navigation.chatsSelectedRoute) { _, newRoute in
      if let newRoute {
        let matchesPendingTarget = appState.navigation.pendingScrollTarget?.matches(
          kind: newRoute.kind,
          conversationID: newRoute.conversationID
        ) ?? false
        if !matchesPendingTarget {
          prefetch(newRoute)
        }
      }
    }
    .onChange(of: viewModel.snapshotGeneration) { _, _ in
      refreshOpenChat()
    }
    .onChange(of: viewModel.retainingDirectContactIDs) { _, _ in
      refreshOpenChat()
    }
    .onChange(of: appState.connectedDevice?.radioID) { _, _ in
      dismissStaleRoomAuthentication()
    }
    .onChange(of: appState.currentRadioID) { _, _ in
      dismissStaleRoomAuthentication()
      globalSearchState.handleRadioChanged()
    }
    .onDisappear {
      hitResolutionTask?.cancel()
      globalSearchState.cancel()
    }
    .modifier(ChatsConversationSheets(
      viewModel: viewModel,
      showingNewChat: $showingNewChat,
      showingChannelOptions: $showingChannelOptions,
      roomToAuthenticate: $roomToAuthenticate,
      roomToDelete: $roomToDelete,
      showRoomDeleteAlert: $showRoomDeleteAlert,
      channelDeleteFailure: $channelDeleteFailure,
      showChannelDeleteFailed: $showChannelDeleteFailed,
      newChatContact: $newChatContact,
      newChannel: $newChannel,
      navigate: { navigate(to: $0) },
      deleteChannelConversation: actions.deleteChannelConversation,
      deleteRoom: actions.deleteRoom
    ))
  }

  private func refreshOpenChat() {
    appState.navigation.refreshChatsSelection(
      from: viewModel.allConversations,
      retainingDirectContactIDs: viewModel.retainingDirectContactIDs
    )
  }

  private func navigate(to route: ChatRoute) {
    if case let .room(session) = route, !session.isConnected {
      appState.navigation.navigateToRoom(with: session)
      return
    }

    appState.navigation.selectChatsRoot(route)
  }

  private func prefetch(_ route: ChatRoute) {
    guard let conversation = route.chatConversationType else { return }
    appState.prefetchConversation(
      conversation,
      envInputs: appState.chatEnvInputs(
        for: conversation,
        themeID: theme.id,
        isDark: colorScheme == .dark,
        isHighContrast: colorSchemeContrast == .increased,
        contentSizeCategory: AppearanceToken.contentSizeCategoryToken(dynamicTypeSize)
      )
    )
  }

  private func clearNavigationIfActive(_ route: ChatRoute) {
    if appState.navigation.chatsSelectedRoute == route {
      appState.navigation.setChatsRoute(nil)
    }
  }

  private func dismissStaleRoomAuthentication() {
    guard let session = roomToAuthenticate else { return }
    guard ChatsRadioScopedSheets.shouldKeepRoomAuth(
      sessionRadioID: session.radioID,
      currentRadioID: appState.currentRadioID,
      hasConnectedDevice: appState.connectedDevice != nil
    ) else {
      roomToAuthenticate = nil
      return
    }
  }

  private func handleSelectMessageHit(_ hit: GlobalMessageSearchHit) {
    hitResolutionTask?.cancel()
    let tokens = globalSearchState.queryTokens
    let expectedRadioID = appState.currentRadioID

    if let conversation = GlobalSearchHitNavigation.cachedConversation(for: hit, in: viewModel) {
      GlobalSearchHitNavigation.navigate(
        to: conversation,
        hit: hit,
        tokens: tokens,
        navigation: appState.navigation
      )
      return
    }

    guard let expectedRadioID, let dataStore = appState.offlineDataStore else { return }
    hitResolutionTask = Task { @MainActor in
      let resolved = await GlobalSearchHitNavigation.fetchConversation(
        for: hit,
        radioID: expectedRadioID,
        dataStore: dataStore
      )
      guard !Task.isCancelled, appState.currentRadioID == expectedRadioID, let resolved else { return }
      GlobalSearchHitNavigation.navigate(
        to: resolved,
        hit: hit,
        tokens: tokens,
        navigation: appState.navigation
      )
    }
  }
}
