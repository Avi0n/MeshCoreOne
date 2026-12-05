import Foundation
import MC1Services

extension ChatViewModel {
  func ensureMessageLoadedForSearch(id: UUID, sortDate: Date) async -> Bool {
    let channel = currentChannel
    let reactions: ChatTimeline.ReactionIndexing? = if let service = reactionServiceProvider() {
      if let channel {
        ChatTimeline.ReactionIndexing(
          service: service,
          scope: .channel(channel, localNodeName: connectedDeviceProvider()?.nodeName)
        )
      } else if let currentContact {
        ChatTimeline.ReactionIndexing(service: service, scope: .direct(currentContact))
      } else {
        nil
      }
    } else {
      nil
    }

    let loaded = await timeline.ensureMessageLoadedForSearch(
      id: id,
      sortDate: sortDate,
      reactions: reactions
    )
    guard loaded else { return false }

    if let channel {
      for message in messages {
        if let senderName = message.senderNodeName {
          addChannelSenderIfNew(senderName, radioID: channel.radioID, timestamp: message.timestamp)
        }
      }
    }
    return true
  }
}
