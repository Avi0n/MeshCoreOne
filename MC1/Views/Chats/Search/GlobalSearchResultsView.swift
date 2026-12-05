import MC1Services
import SwiftUI

private enum GlobalSearchLayout {
  static let collapsedConversationLimit = 3
  static let rowSeparatorLeadingInset: CGFloat = 72
  static let sectionHeaderHorizontalPadding: CGFloat = 16
  static let sectionHeaderVerticalPadding: CGFloat = 12
  static let rowHorizontalPadding: CGFloat = 16
  static let rowVerticalPadding: CGFloat = 10
  static let avatarSize: CGFloat = 44
  static let headerProgressScale: CGFloat = 0.75
}

struct GlobalSearchResultsView<ConversationRowView: View>: View {
  private struct ConversationLookupKey: Hashable {
    let kind: GlobalMessageSearchHit.ConversationKind
    let id: UUID
  }

  let searchText: String
  let selectedFilter: ChatFilter
  let matchingConversations: [Conversation]
  let allConversations: [Conversation]
  let searchState: GlobalChatSearchState
  let referenceDate: Date
  @ViewBuilder let conversationRow: (Conversation) -> ConversationRowView
  let onSelectMessageHit: (GlobalMessageSearchHit) -> Void
  let onRetry: () -> Void

  @State private var showAllConversations = false

  private var conversationsByKey: [ConversationLookupKey: Conversation] {
    var lookup: [ConversationLookupKey: Conversation] = [:]
    lookup.reserveCapacity(allConversations.count)
    for conversation in allConversations {
      switch conversation {
      case let .direct(contact):
        lookup[ConversationLookupKey(kind: .direct, id: contact.id)] = conversation
      case let .channel(channel):
        lookup[ConversationLookupKey(kind: .channel, id: channel.id)] = conversation
      case let .room(session):
        lookup[ConversationLookupKey(kind: .room, id: session.id)] = conversation
      }
    }
    return lookup
  }

  private var showsMessagesSection: Bool {
    !searchState.queryTokens.isEmpty
      && (searchState.isSearching || !searchState.hits.isEmpty || searchState.errorMessage != nil)
  }

  private var canCollapseConversations: Bool {
    (!searchState.hits.isEmpty || searchState.isSearching)
      && matchingConversations.count > GlobalSearchLayout.collapsedConversationLimit
  }

  private var visibleConversations: [Conversation] {
    guard canCollapseConversations, !showAllConversations else {
      return matchingConversations
    }
    return Array(matchingConversations.prefix(GlobalSearchLayout.collapsedConversationLimit))
  }

  private var isCompletelyEmpty: Bool {
    matchingConversations.isEmpty
      && searchState.hits.isEmpty
      && !searchState.isSearching
      && searchState.errorMessage == nil
  }

  var body: some View {
    Group {
      if isCompletelyEmpty {
        ContentUnavailableView.search(text: searchText)
          .containerRelativeFrame([.horizontal, .vertical])
      } else {
        let lookup = conversationsByKey
        if !matchingConversations.isEmpty {
          conversationsSection
        }
        if showsMessagesSection {
          messagesSection(lookup: lookup)
        }
      }
    }
    .onChange(of: searchText) { _, _ in
      showAllConversations = false
    }
    .onChange(of: selectedFilter) { _, _ in
      showAllConversations = false
    }
  }

  private var conversationsSection: some View {
    Section {
      ForEach(Array(visibleConversations.enumerated()), id: \.element.id) { index, conversation in
        conversationRow(conversation)
        if index < visibleConversations.count - 1 || canCollapseConversations {
          Divider().padding(.leading, GlobalSearchLayout.rowSeparatorLeadingInset)
        }
      }

      if canCollapseConversations {
        Button {
          showAllConversations.toggle()
        } label: {
          Text(showAllConversations
            ? L10n.Chats.Chats.Search.showFewerConversations
            : L10n.Chats.Chats.Search.seeAllConversations(matchingConversations.count))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, GlobalSearchLayout.rowHorizontalPadding)
            .padding(.vertical, GlobalSearchLayout.rowVerticalPadding)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    } header: {
      sectionHeader(L10n.Chats.Chats.Search.Section.conversations, showSpinner: false)
    }
  }

  private func messagesSection(lookup: [ConversationLookupKey: Conversation]) -> some View {
    Section {
      if searchState.isSearching, searchState.hits.isEmpty {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding(.vertical, GlobalSearchLayout.sectionHeaderVerticalPadding)
      } else if let error = searchState.errorMessage {
        HStack(spacing: 12) {
          Text(error)
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Spacer()
          Button(L10n.Localizable.Common.tryAgain, action: onRetry)
            .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, GlobalSearchLayout.rowHorizontalPadding)
        .padding(.vertical, GlobalSearchLayout.rowVerticalPadding)
      } else {
        let hits = searchState.hits
        ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
          GlobalSearchMessageRow(
            hit: hit,
            conversation: lookup[ConversationLookupKey(kind: hit.conversationKind, id: hit.conversationID)],
            tokens: searchState.queryTokens,
            referenceDate: referenceDate,
            onSelect: { onSelectMessageHit(hit) }
          )
          if index < hits.count - 1 {
            Divider().padding(.leading, GlobalSearchLayout.rowSeparatorLeadingInset)
          }
        }
      }
    } header: {
      sectionHeader(
        L10n.Chats.Chats.Search.Section.messages,
        showSpinner: searchState.isSearching && !searchState.hits.isEmpty
      )
    }
  }

  private func sectionHeader(_ title: String, showSpinner: Bool) -> some View {
    HStack(spacing: 8) {
      Text(title)
        .font(.headline)
        .foregroundStyle(.secondary)
      if showSpinner {
        ProgressView()
          .scaleEffect(GlobalSearchLayout.headerProgressScale)
      }
      Spacer()
    }
    .padding(.horizontal, GlobalSearchLayout.sectionHeaderHorizontalPadding)
    .padding(.vertical, GlobalSearchLayout.sectionHeaderVerticalPadding)
    .accessibilityAddTraits(.isHeader)
  }
}

private struct GlobalSearchMessageRow: View {
  let hit: GlobalMessageSearchHit
  let conversation: Conversation?
  let tokens: [String]
  let referenceDate: Date
  let onSelect: () -> Void

  private var displayTitle: String {
    if let conversation {
      return conversation.displayName
    }
    if hit.conversationKind == .channel, hit.conversationTitle.isEmpty, let index = hit.channelIndex {
      return L10n.Chats.Chats.Channel.defaultName(Int(index))
    }
    return hit.conversationTitle
  }

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 12) {
        avatarView

        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 4) {
            Text(displayTitle)
              .font(.headline)
              .foregroundStyle(.primary)
              .lineLimit(1)

            Spacer()

            ConversationTimestamp(date: hit.sortDate, referenceDate: referenceDate)
          }

          SearchSnippetText(
            text: hit.displayText,
            tokens: tokens,
            senderPrefix: hit.conversationKind == .direct ? nil : hit.senderName
          )
        }
      }
      .padding(.horizontal, GlobalSearchLayout.rowHorizontalPadding)
      .padding(.vertical, GlobalSearchLayout.rowVerticalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private var avatarView: some View {
    switch hit.conversationKind {
    case .direct:
      if case let .direct(contact) = conversation {
        ContactAvatar(contact: contact, size: GlobalSearchLayout.avatarSize)
      } else {
        ContactAvatar(name: displayTitle, size: GlobalSearchLayout.avatarSize)
      }
    case .channel:
      if case let .channel(channel) = conversation {
        ChannelAvatar(channel: channel, size: GlobalSearchLayout.avatarSize)
      } else {
        ChannelAvatar(
          channel: ChannelDTO(
            id: hit.conversationID,
            radioID: UUID(),
            index: hit.channelIndex ?? 0,
            name: hit.conversationTitle,
            secret: Data(),
            isEnabled: true,
            lastMessageDate: nil,
            unreadCount: 0
          ),
          size: GlobalSearchLayout.avatarSize
        )
      }
    case .room:
      if case let .room(session) = conversation {
        NodeAvatar(publicKey: session.publicKey, role: .roomServer, size: GlobalSearchLayout.avatarSize)
      } else {
        NodeAvatar(publicKey: Data(), role: .roomServer, size: GlobalSearchLayout.avatarSize)
      }
    }
  }
}
