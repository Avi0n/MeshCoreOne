import Foundation
import MC1Services

@MainActor
enum GlobalSearchHitNavigation {
  static func cachedConversation(for hit: GlobalMessageSearchHit, in viewModel: ChatViewModel) -> Conversation? {
    for conversation in viewModel.allConversations {
      switch (hit.conversationKind, conversation) {
      case let (.direct, .direct(contact)) where contact.id == hit.conversationID:
        return conversation
      case let (.channel, .channel(channel)) where channel.id == hit.conversationID:
        return conversation
      case let (.room, .room(session)) where session.id == hit.conversationID:
        return conversation
      default:
        continue
      }
    }
    switch hit.conversationKind {
    case .direct:
      return viewModel.conversations.first {
        $0.id == hit.conversationID
          && !$0.isBlocked
          && $0.type != .repeater
          && $0.type != .sensor
      }.map { .direct($0) }
    case .channel:
      return viewModel.channels.first {
        $0.id == hit.conversationID && (!$0.name.isEmpty || $0.hasSecret)
      }.map { .channel($0) }
    case .room:
      return viewModel.roomSessions.first {
        $0.id == hit.conversationID && $0.isRoom
      }.map { .room($0) }
    }
  }

  static func fetchConversation(
    for hit: GlobalMessageSearchHit,
    radioID: UUID,
    dataStore: DataStore
  ) async -> Conversation? {
    switch hit.conversationKind {
    case .direct:
      guard let contact = try? await dataStore.fetchContact(id: hit.conversationID),
            contact.radioID == radioID,
            !contact.isBlocked,
            contact.type != .repeater,
            contact.type != .sensor else {
        return nil
      }
      return .direct(contact)
    case .channel:
      guard let channelIndex = hit.channelIndex,
            let channel = try? await dataStore.fetchChannel(radioID: radioID, index: channelIndex),
            !channel.name.isEmpty || channel.hasSecret else {
        return nil
      }
      return .channel(channel)
    case .room:
      guard let session = try? await dataStore.fetchRemoteNodeSession(id: hit.conversationID),
            session.radioID == radioID,
            session.isRoom else {
        return nil
      }
      return .room(session)
    }
  }

  static func navigate(
    to conversation: Conversation,
    hit: GlobalMessageSearchHit,
    tokens: [String],
    navigation: NavigationCoordinator
  ) {
    switch conversation {
    case let .direct(contact):
      navigation.navigateToChat(
        with: contact,
        scrollToMessageID: hit.id,
        deliveryMode: .centeredWindow,
        highlightTokens: tokens
      )
    case let .channel(channel):
      navigation.navigateToChannel(
        with: channel,
        scrollToMessageID: hit.id,
        deliveryMode: .centeredWindow,
        highlightTokens: tokens
      )
    case let .room(session):
      navigation.navigateToRoom(
        with: session,
        scrollToMessageID: hit.id,
        allowDisconnectedHistory: true,
        highlightTokens: tokens
      )
    }
  }
}
