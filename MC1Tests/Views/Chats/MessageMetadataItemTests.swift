import Foundation
@testable import MC1
import MC1Services
import Testing

@Suite("Message metadata items")
struct MessageMetadataItemTests {
  private let radioID = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!
  private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func `incoming multi arrival switching updates hops, path hash, SNR, and received rows`() {
    let path1 = encodePathLen(hashSize: 2, hopCount: 3)
    let path2 = encodePathLen(hashSize: 3, hopCount: 1)
    let received1 = baseDate.addingTimeInterval(2)
    let received2 = baseDate.addingTimeInterval(9)
    let message = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      pathLength: path1,
      snr: 7.0,
      createdAt: received1,
      routeType: .flood
    )
    let arrival1 = MessagePathArrival(
      id: UUID(),
      pathNodes: Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06]),
      pathLength: path1,
      snr: 7.0,
      rssi: nil,
      receivedAt: received1
    )
    let arrival2 = MessagePathArrival(
      id: UUID(),
      pathNodes: Data([0xAA, 0xBB, 0xCC]),
      pathLength: path2,
      snr: -8.0,
      rssi: nil,
      receivedAt: received2
    )

    let firstItems = MessageMetadataItem.items(
      for: message,
      activeArrival: arrival1,
      selectedArrivalIndex: nil,
      arrivalCount: 2
    )
    let secondItems = MessageMetadataItem.items(
      for: message,
      activeArrival: arrival2,
      selectedArrivalIndex: 1,
      arrivalCount: 2
    )

    #expect(
      item("hops", in: firstItems)?.value
        == "\(L10n.Chats.Chats.Message.Detail.Summary.hopPlural(3)) · \(L10n.Chats.Chats.Path.Arrival.first)"
    )
    #expect(item("pathHash", in: firstItems)?.value == L10n.Chats.Chats.Message.Detail.Value.pathHashBytes(2))
    #expect(item("snr", in: firstItems)?.valueTone == .signal(SNRQuality(snr: 7.0)))
    #expect(item("received", in: firstItems)?.value == received1.formatted(date: .abbreviated, time: .standard))

    #expect(
      item("hops", in: secondItems)?.value
        == "\(L10n.Chats.Chats.Message.Detail.Summary.hopSingular) · \(L10n.Chats.Chats.Message.Detail.Summary.arrivalIndex(2))"
    )
    #expect(item("pathHash", in: secondItems)?.value == L10n.Chats.Chats.Message.Detail.Value.pathHashBytes(3))
    #expect(item("snr", in: secondItems)?.valueTone == .signal(SNRQuality(snr: -8.0)))
    #expect(item("received", in: secondItems)?.value == received2.formatted(date: .abbreviated, time: .standard))
  }

  @Test
  func `incoming direct DM preserves Direct hop label`() {
    let message = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      pathLength: 0,
      snr: 3.5,
      routeType: .direct
    )

    let items = MessageMetadataItem.items(
      for: message,
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )

    #expect(item("hops", in: items)?.value == L10n.Chats.Chats.Message.Hops.direct)
  }

  @Test
  func `incoming tcFlood region item handles unique, unknown, and ambiguous scopes`() {
    let uniqueMessage = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: .tcFlood,
      regionScope: "Cascade",
      regionScopeMatches: []
    )
    let unknownMessage = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: .tcFlood,
      regionScope: nil,
      regionScopeMatches: []
    )
    let ambiguousMessage = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: .tcFlood,
      regionScope: nil,
      regionScopeMatches: ["North", "South"]
    )

    let uniqueRegion = item(
      "region",
      in: MessageMetadataItem.items(for: uniqueMessage, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    )
    let unknownRegion = item(
      "region",
      in: MessageMetadataItem.items(for: unknownMessage, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    )
    let ambiguousRegion = item(
      "region",
      in: MessageMetadataItem.items(for: ambiguousMessage, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    )

    #expect(uniqueRegion?.label == L10n.Chats.Chats.ChannelInfo.region)
    #expect(uniqueRegion?.value == "Cascade")

    #expect(unknownRegion?.label == L10n.Chats.Chats.ChannelInfo.region)
    #expect(unknownRegion?.value == L10n.Chats.Chats.Message.Detail.Value.regionUnknown)

    #expect(ambiguousRegion?.label == L10n.Chats.Chats.Message.Detail.Label.regionAmbiguous)
    #expect(ambiguousRegion?.value == ListFormatter.localizedString(byJoining: ["North", "South"]))
  }

  @Test
  func `incoming region row shows unscoped floods and omits unknown or direct routes`() {
    let unscoped = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: .flood,
      regionScope: "Cascade"
    )
    let direct = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      routeType: .direct,
      regionScope: "Cascade"
    )
    let transportDirect = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      pathLength: PacketBuilder.floodPathSentinel,
      routeType: .tcDirect,
      regionScope: "Cascade"
    )
    let uncorrelated = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: nil
    )
    let storedFlood = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: nil,
      regionScope: "Cascade"
    )
    let storedAmbiguous = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      routeType: nil,
      regionScopeMatches: ["North", "South"]
    )
    let uncorrelatedDirect = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      pathLength: PacketBuilder.floodPathSentinel,
      routeType: nil,
      regionScope: "Cascade"
    )

    let unscopedRegion = item(
      "region",
      in: MessageMetadataItem.items(for: unscoped, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    )
    #expect(unscopedRegion?.label == L10n.Chats.Chats.ChannelInfo.region)
    #expect(unscopedRegion?.value == L10n.Chats.Chats.ChannelInfo.Region.allRegions)

    #expect(regionItem(for: direct) == nil)
    #expect(regionItem(for: transportDirect) == nil)
    #expect(regionItem(for: uncorrelated) == nil)
    #expect(regionItem(for: uncorrelatedDirect) == nil)

    let stored = regionItem(for: storedFlood)
    #expect(stored?.label == L10n.Chats.Chats.ChannelInfo.region)
    #expect(stored?.value == "Cascade")

    let ambiguous = regionItem(for: storedAmbiguous)
    #expect(ambiguous?.label == L10n.Chats.Chats.Message.Detail.Label.regionAmbiguous)
    #expect(ambiguous?.value == ListFormatter.localizedString(byJoining: ["North", "South"]))
  }

  @Test
  func `incoming adjusted clock adds badge on Sent and includes Original Send Time`() {
    let message = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      timestamp: 1_700_003_600,
      timestampCorrected: true,
      senderTimestamp: 1_700_000_000,
      routeType: .flood
    )

    let items = MessageMetadataItem.items(
      for: message,
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )

    let sentItem = item("sent", in: items)
    let originalItem = item("originalSendTime", in: items)

    #expect(sentItem?.value == message.senderDate.formatted(date: .abbreviated, time: .standard))
    #expect(sentItem?.badge == L10n.Chats.Chats.Message.Detail.Value.adjusted)
    #expect(originalItem?.value == message.wireSentDate.formatted(date: .abbreviated, time: .standard))
  }

  @Test
  func `outgoing DM sent vs channel sent status values, tones, RTT, repeats, and MECP payload`() {
    let dmSent = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .outgoing,
      status: .sent,
      routeType: .direct
    )
    let channelSent = makeMessage(
      channelIndex: 0,
      direction: .outgoing,
      status: .sent,
      text: "MECP/0/M01",
      roundTripTime: 310,
      heardRepeats: 1,
      routeType: .flood
    )

    let dmItems = MessageMetadataItem.items(for: dmSent, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    let channelItems = MessageMetadataItem.items(
      for: channelSent,
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )

    let dmStatus = item("status", in: dmItems)
    let channelStatus = item("status", in: channelItems)

    #expect(dmStatus?.value == L10n.Chats.Chats.Message.Status.sending)
    #expect(dmStatus?.valueTone == .secondary)

    #expect(channelStatus?.value == L10n.Chats.Chats.Message.Status.sent)
    #expect(channelStatus?.valueTone == .positive)
    #expect(item("roundTrip", in: channelItems)?.value == L10n.Chats.Chats.Message.Detail.Value.roundTripMs(310))
    #expect(
      item("heardRepeats", in: channelItems)?.value
        == L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsSingular
    )
    #expect(item("mecp", in: channelItems)?.value == "MECP/0/M01")
  }

  @Test
  func `room incoming and outgoing items expose Received vs Round Trip and MECP payload`() {
    let incoming = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x11, 0x22, 0x33, 0x44]),
      authorName: "Alice",
      text: "MECP/0/M01",
      timestamp: 1_700_000_000,
      createdAt: baseDate.addingTimeInterval(4),
      isFromSelf: false,
      status: .delivered
    )
    let outgoing = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x55, 0x66, 0x77, 0x88]),
      authorName: "Me",
      text: "Plain reply",
      timestamp: 1_700_000_000,
      createdAt: baseDate,
      isFromSelf: true,
      status: .delivered,
      roundTripTime: 250
    )

    let incomingItems = MessageMetadataItem.items(for: incoming)
    let outgoingItems = MessageMetadataItem.items(for: outgoing)

    #expect(item("status", in: incomingItems)?.valueTone == .positive)
    #expect(item("received", in: incomingItems)?.value == incoming.createdAt.formatted(date: .abbreviated, time: .standard))
    #expect(item("roundTrip", in: incomingItems) == nil)
    #expect(item("mecp", in: incomingItems)?.value == "MECP/0/M01")

    #expect(item("roundTrip", in: outgoingItems)?.value == L10n.Chats.Chats.Message.Detail.Value.roundTripMs(250))
    #expect(item("received", in: outgoingItems) == nil)
    #expect(item("mecp", in: outgoingItems) == nil)
  }

  private func item(_ id: String, in items: [MessageMetadataItem]) -> MessageMetadataItem? {
    items.first { $0.id == id }
  }

  private func regionItem(for message: MessageDTO) -> MessageMetadataItem? {
    item(
      "region",
      in: MessageMetadataItem.items(for: message, activeArrival: nil, selectedArrivalIndex: nil, arrivalCount: 1)
    )
  }

  private func makeMessage(
    contactID: UUID? = nil,
    channelIndex: UInt8? = nil,
    direction: MessageDirection,
    status: MessageStatus,
    text: String = "Test message",
    pathLength: UInt8 = 0,
    snr: Double? = nil,
    timestamp: UInt32 = 1_700_000_000,
    createdAt: Date? = nil,
    roundTripTime: UInt32? = nil,
    heardRepeats: Int = 0,
    timestampCorrected: Bool = false,
    senderTimestamp: UInt32? = nil,
    routeType: RouteType? = nil,
    regionScope: String? = nil,
    regionScopeMatches: [String] = []
  ) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: contactID,
      channelIndex: channelIndex,
      text: text,
      timestamp: timestamp,
      createdAt: createdAt ?? baseDate,
      direction: direction,
      status: status,
      textType: .plain,
      ackCode: nil,
      pathLength: pathLength,
      snr: snr,
      senderKeyPrefix: nil,
      senderNodeName: "Sender",
      isRead: true,
      replyToID: nil,
      roundTripTime: roundTripTime,
      heardRepeats: heardRepeats,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      timestampCorrected: timestampCorrected,
      senderTimestamp: senderTimestamp,
      routeType: routeType,
      regionScope: regionScope,
      regionScopeMatches: regionScopeMatches
    )
  }

  @Test
  func `meshSeqItems emits metadata for mixed-prose, multi-sequence with unique IDs, and skips sq1:hello`() {
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let mixedChannel = makeMessage(
      contactID: nil,
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      text: "listen to \(ringtone)!"
    )
    let mixedItems = MessageMetadataItem.items(
      for: mixedChannel,
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )
    #expect(item("meshseqDuration", in: mixedItems) != nil)
    #expect(item("meshseqTempo", in: mixedItems) != nil)
    #expect(item("meshseqParts", in: mixedItems) != nil)
    #expect(item("meshseqTransport", in: mixedItems)?.value == L10n.Chats.Chats.Meshseq.Detail.transportText)
    #expect(item("meshseqPayload", in: mixedItems) != nil)

    let roomMulti = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x01]),
      authorName: "Ada",
      text: "\(ringtone) and \(ringtone)",
      timestamp: 100,
      isFromSelf: false
    )
    let roomItems = MessageMetadataItem.items(for: roomMulti)
    let durationIDs = roomItems.filter { $0.id.hasPrefix("meshseqDuration") }.map(\.id)
    #expect(durationIDs == ["meshseqDuration-0", "meshseqDuration-1"])
    #expect(!roomItems.contains { $0.id.hasPrefix("meshseqTransport") })

    let ordinaryText = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      text: "sq1:hello"
    )
    let ordinaryItems = MessageMetadataItem.items(
      for: ordinaryText,
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )
    #expect(!ordinaryItems.contains { $0.id.hasPrefix("meshseq") })
  }
}
