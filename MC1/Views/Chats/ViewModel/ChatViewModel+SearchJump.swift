import Foundation
import MC1Services

extension ChatViewModel {
  func jumpToMessageForSearch(id: UUID) async -> TimelineJumpOutcome {
    let channel = currentChannel
    let outcome = await timeline.jumpToMessageForSearch(id: id)
    guard outcome == .loaded else { return outcome }

    if let channel {
      registerChannelSenders(from: messages, radioID: channel.radioID)
    }
    return .loaded
  }

  @discardableResult
  func returnToLiveTail() async -> Bool {
    let channel = currentChannel
    let reactions = makeReactionIndexing(contact: currentContact, channel: channel)

    let outcome = await timeline.returnToLiveTail(reactions: reactions)
    switch outcome {
    case .loaded:
      if let channel {
        registerChannelSenders(from: messages, radioID: channel.radioID)
      }
      return true
    case let .failed(error):
      errorBannerMessage = L10n.Chats.Chats.Error.loadOlderMessagesFailed
      logger.error("Failed to return to live tail: \(error)")
      return false
    case .messageNotFound, .cancelled, .unavailable:
      return false
    }
  }

  func openTimelineWithCenteredFallback(
    _ conversation: ChatConversationType,
    reactions: ChatTimeline.ReactionIndexing?,
    populateMode: ChatPopulateMode
  ) async -> ChatTimelinePopulator.Outcome {
    var outcome = await timeline.open(
      conversation,
      reactions: reactions,
      populateMode: populateMode
    )
    if case .messageNotFound = outcome,
       case .centered = populateMode,
       !Task.isCancelled {
      outcome = await timeline.open(
        conversation,
        reactions: reactions,
        populateMode: .replace
      )
    }
    return outcome
  }

  func reattachLiveTailIfDetached(wasDetached: Bool) async {
    guard wasDetached || timeline.renderState.hasNewerMessages else { return }
    if await returnToLiveTail() {
      liveTailScrollSignal &+= 1
    }
  }

  func registerChannelSenders(from pageMessages: [MessageDTO], radioID: UUID) {
    for message in pageMessages {
      if let senderName = message.senderNodeName {
        addChannelSenderIfNew(senderName, radioID: radioID, timestamp: message.timestamp)
      }
    }
  }

  func makeReactionIndexing(
    contact: ContactDTO?,
    channel: ChannelDTO?
  ) -> ChatTimeline.ReactionIndexing? {
    guard let service = reactionServiceProvider() else { return nil }
    if let channel {
      return ChatTimeline.ReactionIndexing(
        service: service,
        scope: .channel(channel, localNodeName: connectedDeviceProvider()?.nodeName)
      )
    }
    if let contact {
      return ChatTimeline.ReactionIndexing(service: service, scope: .direct(contact))
    }
    return nil
  }

  func reassertActiveConversationForReconnect(_ conversation: ChatConversationType) {
    switch conversation {
    case let .dm(contact):
      notificationService?.setActiveConversation(contactID: contact.id)
    case let .channel(channel):
      notificationService?.setActiveConversation(
        channelIndex: channel.index,
        channelRadioID: channel.radioID
      )
    }
    timeline.writer?.updateRenderState {
      $0.with(isLoadingOlder: false, isLoadingNewer: false)
    }
  }
}
