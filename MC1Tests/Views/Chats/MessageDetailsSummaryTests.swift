import Foundation
@testable import MC1
import MC1Services
import Testing

@Suite("Message details summary")
struct MessageDetailsSummaryTests {
  private let radioID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
  private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func `incoming multi arrival channel first selection uses SNR quality, hop count, and arrival count`() {
    let message = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      pathLength: encodePathLen(hashSize: 1, hopCount: 2),
      snr: 6.5,
      pathNodes: Data([0xA1, 0xB2]),
      routeType: .flood
    )
    let arrival = MessagePathArrival(
      id: UUID(),
      pathNodes: Data([0xA1, 0xB2]),
      pathLength: encodePathLen(hashSize: 1, hopCount: 2),
      snr: 6.5,
      rssi: nil,
      receivedAt: baseDate
    )

    let summary = MessageDetailsSummary.make(
      message: message,
      availability: MessageActionAvailability(message: message),
      activeArrival: arrival,
      selectedArrivalIndex: nil,
      arrivalCount: 2
    )

    let expectedSNR = MessageDetailsSummary.formattedSNRWithQuality(6.5)
    #expect(summary.title == L10n.Chats.Chats.Message.Action.pathAndDetails)
    #expect(summary.systemImage == "point.topleft.down.to.point.bottomright.curvepath")
    #expect(summary.signalQuality == expectedSNR.quality)
    #expect(summary.subtitle.contains(expectedSNR.text))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.hopPlural(2)))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.arrivalsPlural(2)))
  }

  @Test
  func `incoming multi arrival channel second selection updates SNR, singular hop, and arrival badge`() {
    let message = makeMessage(
      channelIndex: 0,
      direction: .incoming,
      status: .delivered,
      pathLength: encodePathLen(hashSize: 1, hopCount: 3),
      snr: 5.0,
      pathNodes: Data([0xD1, 0xD2, 0xD3]),
      routeType: .flood
    )
    let secondArrival = MessagePathArrival(
      id: UUID(),
      pathNodes: Data([0xC3]),
      pathLength: encodePathLen(hashSize: 1, hopCount: 1),
      snr: -8.0,
      rssi: nil,
      receivedAt: baseDate.addingTimeInterval(5)
    )

    let summary = MessageDetailsSummary.make(
      message: message,
      availability: MessageActionAvailability(message: message),
      activeArrival: secondArrival,
      selectedArrivalIndex: 1,
      arrivalCount: 2
    )

    let expectedSNR = MessageDetailsSummary.formattedSNRWithQuality(-8.0)
    #expect(summary.signalQuality == expectedSNR.quality)
    #expect(summary.subtitle.contains(expectedSNR.text))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.hopSingular))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.arrivalIndex(2)))
    #expect(!summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.arrivalsPlural(2)))
  }

  @Test
  func `incoming direct DM with adjusted clock shows Message Details and adjusted indicator`() {
    let message = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .incoming,
      status: .delivered,
      pathLength: 0,
      snr: 4.0,
      timestamp: 1_700_003_600,
      timestampCorrected: true,
      senderTimestamp: 1_700_000_000,
      routeType: .direct
    )

    let summary = MessageDetailsSummary.make(
      message: message,
      availability: MessageActionAvailability(message: message),
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )

    #expect(summary.title == L10n.Chats.Chats.Message.Action.messageDetails)
    #expect(summary.systemImage == "info.circle")
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Hops.direct))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Value.adjusted))
  }

  @Test
  func `outgoing DM sent maps to Sending while channel sent maps to Sent`() {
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
      routeType: .flood
    )

    #expect(MessageDetailsSummary.deliveryStatusText(for: dmSent) == L10n.Chats.Chats.Message.Status.sending)
    #expect(MessageDetailsSummary.deliveryStatusText(for: channelSent) == L10n.Chats.Chats.Message.Status.sent)

    let dmSummary = MessageDetailsSummary.make(
      message: dmSent,
      availability: MessageActionAvailability(message: dmSent),
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )
    #expect(dmSummary.title == L10n.Chats.Chats.Message.Action.messageDetails)
    #expect(dmSummary.subtitle.hasPrefix(L10n.Chats.Chats.Message.Status.sending))
  }

  @Test
  func `outgoing delivered channel with RTT and repeats shows Repeat Details`() {
    let message = makeMessage(
      channelIndex: 0,
      direction: .outgoing,
      status: .delivered,
      roundTripTime: 420,
      heardRepeats: 2,
      routeType: .flood
    )

    let summary = MessageDetailsSummary.make(
      message: message,
      availability: MessageActionAvailability(message: message),
      activeArrival: nil,
      selectedArrivalIndex: nil,
      arrivalCount: 1
    )

    #expect(summary.title == L10n.Chats.Chats.Message.Action.repeatDetails)
    #expect(summary.systemImage == "arrow.triangle.branch")
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Status.delivered))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Value.roundTripMs(420)))
    #expect(summary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Summary.heardRepeatsPlural(2)))
  }

  @Test
  func `outgoing retrying and failed delivery status formatting`() {
    let retryingWithLimit = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .outgoing,
      status: .retrying,
      retryAttempt: 1,
      maxRetryAttempts: 3,
      routeType: .direct
    )
    let retryingUnlimited = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .outgoing,
      status: .retrying,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      routeType: .direct
    )
    let failed = makeMessage(
      contactID: UUID(),
      channelIndex: nil,
      direction: .outgoing,
      status: .failed,
      routeType: .direct
    )

    #expect(
      MessageDetailsSummary.deliveryStatusText(for: retryingWithLimit)
        == L10n.Chats.Chats.Message.Status.retryingAttempt(3, 4)
    )
    #expect(
      MessageDetailsSummary.deliveryStatusText(for: retryingUnlimited)
        == L10n.Chats.Chats.Message.Status.retrying
    )
    #expect(
      MessageDetailsSummary.deliveryStatusText(for: failed)
        == L10n.Chats.Chats.Message.Status.failed
    )
  }

  @Test
  func `room incoming and outgoing summaries format status with time or RTT`() {
    let incoming = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x11, 0x22, 0x33, 0x44]),
      authorName: "Alice",
      text: "Hello room",
      timestamp: 1_700_000_000,
      createdAt: baseDate,
      isFromSelf: false,
      status: .delivered
    )
    let outgoing = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x55, 0x66, 0x77, 0x88]),
      authorName: "Me",
      text: "Echo",
      timestamp: 1_700_000_000,
      createdAt: baseDate,
      isFromSelf: true,
      status: .delivered,
      roundTripTime: 185
    )

    let incomingSummary = MessageDetailsSummary.make(roomMessage: incoming)
    let outgoingSummary = MessageDetailsSummary.make(roomMessage: outgoing)

    #expect(incomingSummary.title == L10n.Chats.Chats.Message.Action.messageDetails)
    #expect(incomingSummary.systemImage == "info.circle")
    #expect(incomingSummary.subtitle.contains(incoming.localizedStatusText))
    #expect(incomingSummary.subtitle.contains(incoming.date.formatted(date: .omitted, time: .shortened)))

    #expect(outgoingSummary.title == L10n.Chats.Chats.Message.Action.messageDetails)
    #expect(outgoingSummary.subtitle.contains(outgoing.localizedStatusText))
    #expect(outgoingSummary.subtitle.contains(L10n.Chats.Chats.Message.Detail.Value.roundTripMs(185)))
  }

  private func makeMessage(
    contactID: UUID? = nil,
    channelIndex: UInt8? = nil,
    direction: MessageDirection,
    status: MessageStatus,
    pathLength: UInt8 = 0,
    snr: Double? = nil,
    pathNodes: Data? = nil,
    timestamp: UInt32 = 1_700_000_000,
    roundTripTime: UInt32? = nil,
    heardRepeats: Int = 0,
    retryAttempt: Int = 0,
    maxRetryAttempts: Int = 0,
    timestampCorrected: Bool = false,
    senderTimestamp: UInt32? = nil,
    routeType: RouteType? = nil
  ) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: contactID,
      channelIndex: channelIndex,
      text: "Test message",
      timestamp: timestamp,
      createdAt: baseDate,
      direction: direction,
      status: status,
      textType: .plain,
      ackCode: nil,
      pathLength: pathLength,
      snr: snr,
      pathNodes: pathNodes,
      senderKeyPrefix: nil,
      senderNodeName: "Sender",
      isRead: true,
      replyToID: nil,
      roundTripTime: roundTripTime,
      heardRepeats: heardRepeats,
      retryAttempt: retryAttempt,
      maxRetryAttempts: maxRetryAttempts,
      timestampCorrected: timestampCorrected,
      senderTimestamp: senderTimestamp,
      routeType: routeType
    )
  }
}
