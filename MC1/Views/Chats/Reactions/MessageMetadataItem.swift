import Foundation
import MC1Services

struct MessageMetadataItem: Identifiable, Equatable, Sendable {
  enum Tone: Equatable, Sendable {
    case secondary
    case signal(SNRQuality)
    case positive
    case warning
    case destructive
  }

  let id: String
  let label: String
  let value: String
  var badge: String?
  var valueTone: Tone = .secondary
  var leadingSystemImage: String?

  static func items(
    for message: MessageDTO,
    activeArrival: MessagePathArrival?,
    selectedArrivalIndex: Int?,
    arrivalCount: Int
  ) -> [MessageMetadataItem] {
    if message.isOutgoing {
      return outgoingItems(for: message)
    }
    return incomingItems(
      for: message,
      activeArrival: activeArrival,
      selectedArrivalIndex: selectedArrivalIndex,
      arrivalCount: arrivalCount
    )
  }

  static func items(for roomMessage: RoomMessageDTO) -> [MessageMetadataItem] {
    var rows: [MessageMetadataItem] = [
      MessageMetadataItem(
        id: "status",
        label: L10n.Chats.Chats.Message.Detail.Label.status,
        value: roomMessage.localizedStatusText,
        valueTone: roomStatusTone(roomMessage.status)
      ),
      MessageMetadataItem(
        id: "sent",
        label: L10n.Chats.Chats.Message.Detail.Label.sent,
        value: roomMessage.date.formatted(date: .abbreviated, time: .standard)
      )
    ]

    if !roomMessage.isFromSelf {
      rows.append(MessageMetadataItem(
        id: "received",
        label: L10n.Chats.Chats.Message.Detail.Label.received,
        value: roomMessage.createdAt.formatted(date: .abbreviated, time: .standard)
      ))
    } else if let rtt = roomMessage.roundTripTime {
      rows.append(MessageMetadataItem(
        id: "roundTrip",
        label: L10n.Chats.Chats.Message.Detail.Label.roundTrip,
        value: L10n.Chats.Chats.Message.Detail.Value.roundTripMs(Int(rtt))
      ))
    }

    if MECPCatalog.canRead(roomMessage.text) {
      rows.append(MessageMetadataItem(
        id: "mecp",
        label: L10n.Chats.Chats.Message.Detail.Label.mecp,
        value: roomMessage.text
      ))
    }

    rows.append(contentsOf: meshSeqItems(text: roomMessage.text, isChannelDatagram: nil))

    return rows
  }

  private static func outgoingItems(for message: MessageDTO) -> [MessageMetadataItem] {
    var rows: [MessageMetadataItem] = [
      MessageMetadataItem(
        id: "status",
        label: L10n.Chats.Chats.Message.Detail.Label.status,
        value: MessageDetailsSummary.deliveryStatusText(for: message),
        valueTone: outgoingStatusTone(for: message)
      ),
      MessageMetadataItem(
        id: "sent",
        label: L10n.Chats.Chats.Message.Detail.Label.sent,
        value: message.senderDate.formatted(date: .abbreviated, time: .standard)
      )
    ]

    if let rtt = message.roundTripTime {
      rows.append(MessageMetadataItem(
        id: "roundTrip",
        label: L10n.Chats.Chats.Message.Detail.Label.roundTrip,
        value: L10n.Chats.Chats.Message.Detail.Value.roundTripMs(Int(rtt))
      ))
    }

    if message.heardRepeats > 0 {
      let repeatsValue = message.heardRepeats == 1
        ? L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsSingular
        : L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsPlural(message.heardRepeats)
      rows.append(MessageMetadataItem(
        id: "heardRepeats",
        label: L10n.Chats.Chats.Message.Detail.Label.heardRepeats,
        value: repeatsValue
      ))
    }

    if MECPCatalog.canRead(message.text) {
      rows.append(MessageMetadataItem(
        id: "mecp",
        label: L10n.Chats.Chats.Message.Detail.Label.mecp,
        value: message.text
      ))
    }

    rows.append(contentsOf: meshSeqItems(
      text: message.text,
      isChannelDatagram: message.channelIndex != nil ? message.isDatagramMeshSeq : nil
    ))

    return rows
  }

  private static func incomingItems(
    for message: MessageDTO,
    activeArrival: MessagePathArrival?,
    selectedArrivalIndex: Int?,
    arrivalCount: Int
  ) -> [MessageMetadataItem] {
    var rows: [MessageMetadataItem] = []

    if let hopValue = incomingHopValue(
      message: message,
      activeArrival: activeArrival,
      selectedArrivalIndex: selectedArrivalIndex,
      arrivalCount: arrivalCount
    ) {
      rows.append(MessageMetadataItem(
        id: "hops",
        label: L10n.Chats.Chats.Message.Detail.Label.hops,
        value: hopValue
      ))
    }

    let hashSize = activeArrival.flatMap { decodePathLen($0.pathLength)?.hashSize } ?? message.pathHashSizeIfKnown
    if let hashSize {
      rows.append(MessageMetadataItem(
        id: "pathHash",
        label: L10n.Chats.Chats.Message.Detail.Label.pathHash,
        value: L10n.Chats.Chats.Message.Detail.Value.pathHashBytes(hashSize)
      ))
    }

    if let region = regionItem(for: message) {
      rows.append(region)
    }

    let snr = activeArrival?.snr ?? message.snr
    if let snr {
      let quality = SNRQuality(snr: snr)
      let unit = L10n.RemoteNodes.RemoteNodes.Status.snrBadgeUnit
      let number = snr.formatted(.number.precision(.fractionLength(1)))
      rows.append(MessageMetadataItem(
        id: "snr",
        label: L10n.Chats.Chats.Message.Detail.Label.snr,
        value: "\(number) \(unit) · \(quality.localizedLabel)",
        valueTone: .signal(quality)
      ))
    }

    if message.hasWireSendTime {
      rows.append(MessageMetadataItem(
        id: "sent",
        label: L10n.Chats.Chats.Message.Detail.Label.sent,
        value: message.senderDate.formatted(date: .abbreviated, time: .standard),
        badge: message.timestampCorrected ? L10n.Chats.Chats.Message.Detail.Value.adjusted : nil
      ))

      if message.timestampCorrected {
        rows.append(MessageMetadataItem(
          id: "originalSendTime",
          label: L10n.Chats.Chats.Message.Detail.Label.originalSendTime,
          value: message.wireSentDate.formatted(date: .abbreviated, time: .standard)
        ))
      }
    }

    let receivedDate = activeArrival?.receivedAt ?? message.createdAt
    rows.append(MessageMetadataItem(
      id: "received",
      label: L10n.Chats.Chats.Message.Detail.Label.received,
      value: receivedDate.formatted(date: .abbreviated, time: .standard)
    ))

    if MECPCatalog.canRead(message.text) {
      rows.append(MessageMetadataItem(
        id: "mecp",
        label: L10n.Chats.Chats.Message.Detail.Label.mecp,
        value: message.text
      ))
    }

    rows.append(contentsOf: meshSeqItems(
      text: message.text,
      isChannelDatagram: message.channelIndex != nil ? message.isDatagramMeshSeq : nil
    ))

    return rows
  }

  private static func incomingHopValue(
    message: MessageDTO,
    activeArrival: MessagePathArrival?,
    selectedArrivalIndex: Int?,
    arrivalCount: Int
  ) -> String? {
    let baseLabel: String? = if message.isDirectRouted {
      L10n.Chats.Chats.Message.Hops.direct
    } else if let hopCount = activeArrival?.hopCount ?? message.hopCount {
      hopCount == 1
        ? L10n.Chats.Chats.Message.Detail.Summary.hopSingular
        : L10n.Chats.Chats.Message.Detail.Summary.hopPlural(hopCount)
    } else {
      IncomingHopDetail.hopLabel(for: message)
    }
    guard let baseLabel else { return nil }
    guard arrivalCount > 1 else { return baseLabel }
    let qualifier = if let selectedArrivalIndex, selectedArrivalIndex > 0 {
      L10n.Chats.Chats.Message.Detail.Summary.arrivalIndex(selectedArrivalIndex + 1)
    } else {
      L10n.Chats.Chats.Path.Arrival.first
    }
    return "\(baseLabel) · \(qualifier)"
  }

  private static func regionItem(for message: MessageDTO) -> MessageMetadataItem? {
    switch message.routeType {
    case .flood:
      regionRow(
        label: L10n.Chats.Chats.ChannelInfo.region,
        value: L10n.Chats.Chats.ChannelInfo.Region.allRegions
      )
    case .tcFlood:
      resolvedRegionItem(for: message) ?? regionRow(
        label: L10n.Chats.Chats.ChannelInfo.region,
        value: L10n.Chats.Chats.Message.Detail.Value.regionUnknown
      )
    case nil where message.isFloodRouted:
      resolvedRegionItem(for: message)
    case .direct, .tcDirect, nil:
      nil
    }
  }

  private static func resolvedRegionItem(for message: MessageDTO) -> MessageMetadataItem? {
    switch RegionScopeSemantics.coalesce(
      scope: message.regionScope,
      matches: message.regionScopeMatches
    ) {
    case .none:
      nil
    case let .unique(name):
      regionRow(label: L10n.Chats.Chats.ChannelInfo.region, value: name)
    case let .ambiguous(names):
      regionRow(
        label: L10n.Chats.Chats.Message.Detail.Label.regionAmbiguous,
        value: ListFormatter.localizedString(byJoining: names)
      )
    }
  }

  private static func regionRow(label: String, value: String) -> MessageMetadataItem {
    MessageMetadataItem(
      id: "region",
      label: label,
      value: value,
      leadingSystemImage: "globe"
    )
  }

  private static func outgoingStatusTone(for message: MessageDTO) -> Tone {
    switch message.status {
    case .delivered:
      .positive
    case .sent:
      message.isChannelMessage ? .positive : .secondary
    case .failed:
      .destructive
    case .retrying:
      .warning
    case .pending, .sending:
      .secondary
    }
  }

  private static func meshSeqItems(text: String, isChannelDatagram: Bool?) -> [MessageMetadataItem] {
    let matches = MeshSeqCodec.findSequences(in: text)
    guard !matches.isEmpty else { return [] }
    let includeIndexSuffix = matches.count > 1
    var rows: [MessageMetadataItem] = []
    for (index, match) in matches.enumerated() {
      let summary = match.makeSummary()
      let suffix = includeIndexSuffix ? "-\(index)" : ""
      if let title = summary.message, !title.isEmpty {
        rows.append(MessageMetadataItem(
          id: "meshseqTitle\(suffix)",
          label: L10n.Chats.Chats.Meshseq.Detail.titleMessage,
          value: title
        ))
      }
      let rounded = max(0, Int(summary.durationSeconds.rounded()))
      rows.append(MessageMetadataItem(
        id: "meshseqDuration\(suffix)",
        label: L10n.Chats.Chats.Meshseq.Detail.duration,
        value: "\(rounded / 60):\(String(format: "%02d", rounded % 60))"
      ))
      rows.append(MessageMetadataItem(
        id: "meshseqTempo\(suffix)",
        label: L10n.Chats.Chats.Meshseq.Detail.tempo,
        value: L10n.Chats.Chats.Meshseq.Detail.tempoValue(summary.bpm, summary.meterLabel)
      ))
      rows.append(MessageMetadataItem(
        id: "meshseqParts\(suffix)",
        label: L10n.Chats.Chats.Meshseq.Detail.parts,
        value: summary.hasDrums
          ? L10n.Chats.Chats.Meshseq.Detail.partsWithDrums(summary.voiceCount)
          : L10n.Chats.Chats.Meshseq.Detail.partsVoicesOnly(summary.voiceCount)
      ))
      if let isChannelDatagram {
        rows.append(MessageMetadataItem(
          id: "meshseqTransport\(suffix)",
          label: L10n.Chats.Chats.Meshseq.Detail.transport,
          value: isChannelDatagram
            ? L10n.Chats.Chats.Meshseq.Detail.transportDatagram
            : L10n.Chats.Chats.Meshseq.Detail.transportText
        ))
      }
      rows.append(MessageMetadataItem(
        id: "meshseqPayload\(suffix)",
        label: L10n.Chats.Chats.Meshseq.Detail.payloadSize,
        value: L10n.Chats.Chats.Meshseq.Detail.payloadBytes(summary.payloadByteCount)
      ))
    }
    return rows
  }

  private static func roomStatusTone(_ status: MessageStatus) -> Tone {
    switch status {
    case .delivered, .sent:
      .positive
    case .failed:
      .destructive
    case .retrying:
      .warning
    case .pending, .sending:
      .secondary
    }
  }
}
