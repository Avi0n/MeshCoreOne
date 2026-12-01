import Foundation
import MC1Services

/// Feed and detail text for a packet, built from its entry and resolved route.
enum LiveMapPacketText {
  private static let separator = " · "

  /// Channel and sender, the advertiser, or a Direct Message's sender and recipient.
  static func subtitle(for entry: RxLogEntryDTO, route: LiveMapRoute, labels: RxLogHopLabels) -> String? {
    switch entry.payloadType {
    case .groupText, .groupData:
      let parts = [entry.channelName, entry.channelSenderName].compactMap(\.self)
      return parts.isEmpty ? nil : parts.joined(separator: separator)
    case .advert:
      return route.origin?.name
    case .textMessage:
      guard let sender = entry.senderPrefix, let recipient = entry.recipientPrefix else { return nil }
      let from = entry.fromContactName ?? route.origin?.name ?? labels.resolvedLabel(for: sender)
      let to = entry.toContactName ?? labels.resolvedLabel(for: recipient)
      return "\(from) → \(to)"
    default:
      return nil
    }
  }

  /// Hop count, the repeater this radio heard (or the next hop of a direct packet), and SNR.
  static func detail(for entry: RxLogEntryDTO, route: LiveMapRoute, labels: RxLogHopLabels) -> String {
    var parts = [labels.hopCountLabel(for: entry)]
    switch RxLogPathFraming(entry: entry) {
    case .traversed:
      if let last = route.hops.last {
        parts.append(L10n.Tools.Tools.LiveMap.Feed.via(hopName(last, labels: labels)))
      }
    case .remaining:
      if let next = entry.pathHopHashes.first {
        parts.append(L10n.Tools.Tools.LiveMap.Feed.next(labels.resolvedLabel(for: next)))
      }
    case .trace:
      if let last = route.hops.last(where: { !$0.isAhead }) {
        parts.append(L10n.Tools.Tools.LiveMap.Feed.via(hopName(last, labels: labels)))
      }
    }
    if let snr = entry.snrDisplayString {
      parts.append(snr)
    }
    return parts.joined(separator: separator)
  }

  /// The resolver's chosen name, so the map and the list name the same node.
  static func hopName(_ hop: LiveMapRoute.Hop, labels: RxLogHopLabels) -> String {
    if labels.isLocal(hop.hash) {
      return labels.hexLabel(for: hop.hash)
    }
    return hop.name ?? labels.hexLabel(for: hop.hash)
  }

  static func confidenceNote(for hop: LiveMapRoute.Hop) -> String {
    if hop.isAhead {
      return L10n.Tools.Tools.LiveMap.Confidence.notReached
    }
    return switch hop.confidence {
    case .exact: L10n.Tools.Tools.LiveMap.Confidence.repeater
    case .fallback: L10n.Tools.Tools.LiveMap.Confidence.fallback(hop.candidateCount)
    case .implausible: L10n.Tools.Tools.LiveMap.Confidence.implausible
    case .unresolved: L10n.Tools.Tools.LiveMap.Confidence.unresolved
    }
  }
}
