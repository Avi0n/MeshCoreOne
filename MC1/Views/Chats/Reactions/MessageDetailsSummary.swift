import Foundation
import MC1Services

struct MessageDetailsSummary: Equatable, Sendable {
  let title: String
  let systemImage: String
  let signalQuality: SNRQuality?
  let subtitle: String

  static func make(
    message: MessageDTO,
    availability: MessageActionAvailability,
    activeArrival: MessagePathArrival?,
    selectedArrivalIndex: Int?,
    arrivalCount: Int
  ) -> MessageDetailsSummary {
    if message.isOutgoing {
      return makeOutgoing(message: message, availability: availability)
    }
    return makeIncoming(
      message: message,
      availability: availability,
      activeArrival: activeArrival,
      selectedArrivalIndex: selectedArrivalIndex,
      arrivalCount: arrivalCount
    )
  }

  static func make(roomMessage: RoomMessageDTO) -> MessageDetailsSummary {
    var parts = [roomMessage.localizedStatusText]
    if roomMessage.isFromSelf, let rtt = roomMessage.roundTripTime {
      parts.append(L10n.Chats.Chats.Message.Detail.Value.roundTripMs(Int(rtt)))
    } else {
      parts.append(roomMessage.date.formatted(date: .omitted, time: .shortened))
    }
    return MessageDetailsSummary(
      title: L10n.Chats.Chats.Message.Action.messageDetails,
      systemImage: "info.circle",
      signalQuality: nil,
      subtitle: parts.joined(separator: " · ")
    )
  }

  static func deliveryStatusText(for message: MessageDTO) -> String {
    switch message.status {
    case .pending, .sending:
      return L10n.Chats.Chats.Message.Status.sending
    case .sent:
      return message.isChannelMessage
        ? L10n.Chats.Chats.Message.Status.sent
        : L10n.Chats.Chats.Message.Status.sending
    case .delivered:
      return L10n.Chats.Chats.Message.Status.delivered
    case .failed:
      return L10n.Chats.Chats.Message.Status.failed
    case .retrying:
      if message.maxRetryAttempts > 0 {
        return L10n.Chats.Chats.Message.Status.retryingAttempt(
          message.retryAttempt + 2,
          message.maxRetryAttempts + 1
        )
      }
      return L10n.Chats.Chats.Message.Status.retrying
    }
  }

  static func formattedSNRWithQuality(_ snr: Double) -> (text: String, quality: SNRQuality) {
    let quality = SNRQuality(snr: snr)
    let unit = L10n.RemoteNodes.RemoteNodes.Status.snrBadgeUnit
    let number = snr.formatted(.number.precision(.fractionLength(1)))
    return ("\(number) \(unit) \(quality.localizedLabel)", quality)
  }

  private static func makeOutgoing(
    message: MessageDTO,
    availability: MessageActionAvailability
  ) -> MessageDetailsSummary {
    var parts = [deliveryStatusText(for: message)]
    if let rtt = message.roundTripTime {
      parts.append(L10n.Chats.Chats.Message.Detail.Value.roundTripMs(Int(rtt)))
    }
    if availability.canShowRepeatDetails {
      let repeatsText = message.heardRepeats == 1
        ? L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsSingular
        : L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsPlural(message.heardRepeats)
      parts.append(repeatsText)
      return MessageDetailsSummary(
        title: L10n.Chats.Chats.Message.Action.repeatDetails,
        systemImage: "arrow.triangle.branch",
        signalQuality: nil,
        subtitle: parts.joined(separator: " · ")
      )
    }
    if message.roundTripTime == nil {
      parts.append(message.senderDate.formatted(date: .omitted, time: .shortened))
    }
    return MessageDetailsSummary(
      title: L10n.Chats.Chats.Message.Action.messageDetails,
      systemImage: "info.circle",
      signalQuality: nil,
      subtitle: parts.joined(separator: " · ")
    )
  }

  private static func makeIncoming(
    message: MessageDTO,
    availability: MessageActionAvailability,
    activeArrival: MessagePathArrival?,
    selectedArrivalIndex: Int?,
    arrivalCount: Int
  ) -> MessageDetailsSummary {
    let resolvedSNR = availability.showsPathDetail ? (activeArrival?.snr ?? message.snr) : message.snr
    let snrSummary = resolvedSNR.map(formattedSNRWithQuality)
    var parts: [String] = []
    if let snrSummary {
      parts.append(snrSummary.text)
    }

    if availability.showsPathDetail {
      if let hopSummary = incomingHopSummary(message: message, hopCount: activeArrival?.hopCount ?? message.hopCount) {
        parts.append(hopSummary)
      }
      if let selectedArrivalIndex, selectedArrivalIndex > 0 {
        parts.append(L10n.Chats.Chats.Message.Detail.Summary.arrivalIndex(selectedArrivalIndex + 1))
      } else if arrivalCount > 1 {
        parts.append(L10n.Chats.Chats.Message.Detail.Summary.arrivalsPlural(arrivalCount))
      }
      return MessageDetailsSummary(
        title: L10n.Chats.Chats.Message.Action.pathAndDetails,
        systemImage: "point.topleft.down.to.point.bottomright.curvepath",
        signalQuality: snrSummary?.quality,
        subtitle: parts.isEmpty ? L10n.Chats.Chats.Message.Action.details : parts.joined(separator: " · ")
      )
    }

    if let hopSummary = incomingHopSummary(message: message, hopCount: message.hopCount) {
      parts.append(hopSummary)
    }
    if message.hasWireSendTime, message.timestampCorrected {
      parts.append(L10n.Chats.Chats.Message.Detail.Value.adjusted)
    }
    if parts.isEmpty {
      parts.append(message.date.formatted(date: .omitted, time: .shortened))
    }
    return MessageDetailsSummary(
      title: L10n.Chats.Chats.Message.Action.messageDetails,
      systemImage: "info.circle",
      signalQuality: snrSummary?.quality,
      subtitle: parts.joined(separator: " · ")
    )
  }

  private static func incomingHopSummary(message: MessageDTO, hopCount: Int?) -> String? {
    if message.isDirectRouted {
      return L10n.Chats.Chats.Message.Hops.direct
    }
    guard let hopCount else { return nil }
    return hopCount == 1
      ? L10n.Chats.Chats.Message.Detail.Summary.hopSingular
      : L10n.Chats.Chats.Message.Detail.Summary.hopPlural(hopCount)
  }
}
