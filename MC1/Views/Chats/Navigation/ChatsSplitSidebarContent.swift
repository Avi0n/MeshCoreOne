import MC1Services
import SwiftUI

struct ChatsSplitSidebarContent: View {
  let viewModel: ChatViewModel
  let filteredPinned: [Conversation]
  let filteredOthers: [Conversation]
  let emptyStateMessage: (title: String, description: String, systemImage: String)
  let hasLoadedOnce: Bool
  let selectedRoute: ChatRoute?

  @Binding var selectedFilter: ChatFilter
  @Binding var searchText: String
  @Binding var showingNewChat: Bool
  @Binding var showingChannelOptions: Bool

  let onSelect: (ChatRoute) -> Void
  let onDeleteConversation: (Conversation) -> Void
  let onAnnounceOfflineStateIfNeeded: () -> Void
  var globalSearchState: GlobalChatSearchState?
  var onSelectMessageHit: ((GlobalMessageSearchHit) -> Void)?

  var body: some View {
    ConversationListContent(
      viewModel: viewModel,
      pinnedConversations: filteredPinned,
      otherConversations: filteredOthers,
      selectedFilter: $selectedFilter,
      searchText: searchText,
      hasLoadedOnce: hasLoadedOnce,
      emptyStateMessage: emptyStateMessage,
      selectedRoute: selectedRoute,
      onSelect: onSelect,
      onDeleteConversation: onDeleteConversation,
      globalSearchState: globalSearchState,
      onSelectMessageHit: onSelectMessageHit
    )
    .modifier(ChatsListModifiers(
      viewModel: viewModel,
      searchText: $searchText,
      showingNewChat: $showingNewChat,
      showingChannelOptions: $showingChannelOptions,
      onAnnounceOfflineStateIfNeeded: onAnnounceOfflineStateIfNeeded
    ))
    .onChange(of: selectedRoute) { oldValue, _ in
      if oldValue != nil {
        viewModel.requestConversationReload()
      }
    }
  }
}
