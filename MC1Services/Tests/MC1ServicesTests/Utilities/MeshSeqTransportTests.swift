import Foundation
@testable import MC1Services
import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("MeshSeq Channel Transport Tests")
struct MeshSeqTransportTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""

  @Test
  func `encodes and decodes preserving double 0x44 header byte and multi-byte sender`() throws {
    let payload = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "Ada 🎶")
    let raw = try MeshSeqCodec.rawPayload(fromText: Self.ringtone)
    #expect(raw.first == MeshSeqTransport.formatByte)

    let unwrapped = try #require(ChannelAppDataEnvelope.decode(payload))
    #expect(unwrapped.senderName == "Ada 🎶")
    #expect(unwrapped.appPayload == Data([MeshSeqTransport.formatByte]) + raw)

    let datagram = ChannelDatagram(
      channelIndex: 1,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: payload,
      snr: 5.0
    )
    let decoded = try #require(ChannelDatagramRegistry.decode(datagram))
    #expect(MeshSeqTransport.applicationDataType == 0x0180)
    #expect(decoded.dataType == MeshSeqTransport.applicationDataType)
    #expect(decoded.senderName == "Ada 🎶")
    #expect(decoded.text == Self.ringtone)

    let legacyDatagram = ChannelDatagram(
      channelIndex: 1,
      pathLength: 0,
      dataType: 0xFFFF,
      data: payload,
      snr: 5.0
    )
    #expect(MeshSeqTransport.decode(legacyDatagram) == nil)
    #expect(ChannelDatagramRegistry.decode(legacyDatagram) == nil)
  }

  @Test
  func `supports empty sender name and exact 163-byte wire boundary`() throws {
    let minimalPayload = Data([0x44, 0x50, 0x80]) // 3-byte valid rev4 header
    let minimalText = MeshSeqCodec.textPrefix + Base91.encode(minimalPayload)
    let emptySenderEncoded = try MeshSeqTransport.encode(text: minimalText, senderName: "")
    let emptySenderDatagram = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: emptySenderEncoded,
      snr: 0
    )
    let emptyDecoded = try #require(MeshSeqTransport.decode(emptySenderDatagram))
    #expect(emptyDecoded.senderName.isEmpty)
    #expect(emptyDecoded.text == minimalText)

    // 2-byte varint + 157-byte sender + 1-byte format (0x44) + 3-byte sq1 payload = 163 bytes
    let exactSender = String(repeating: "a", count: 157)
    let exactEncoded = try MeshSeqTransport.encode(text: minimalText, senderName: exactSender)
    #expect(exactEncoded.count == ChannelAppDataEnvelope.maximumChannelDataBytes)
    let exactDatagram = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: exactEncoded,
      snr: 0
    )
    #expect(MeshSeqTransport.decode(exactDatagram)?.senderName == exactSender)

    let name164 = String(repeating: "b", count: 158)
    let encoded164 = try MeshSeqTransport.encode(text: minimalText, senderName: name164)
    #expect(encoded164.count == 164)
    let datagram164 = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: encoded164,
      snr: 0
    )
    #expect(MeshSeqTransport.decode(datagram164)?.senderName == name164)

    let name165 = String(repeating: "c", count: 159)
    let encoded165 = try MeshSeqTransport.encode(text: minimalText, senderName: name165)
    #expect(encoded165.count == ChannelAppDataEnvelope.maximumReceiveChannelDataBytes)
    let datagram165 = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: encoded165,
      snr: 0
    )
    #expect(MeshSeqTransport.decode(datagram165)?.senderName == name165)

    let overReceiveEncoded = try MeshSeqTransport.encode(text: minimalText, senderName: name165 + "d")
    #expect(overReceiveEncoded.count == ChannelAppDataEnvelope.maximumReceiveChannelDataBytes + 1)
    let overReceiveDatagram = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: overReceiveEncoded,
      snr: 0
    )
    #expect(MeshSeqTransport.decode(overReceiveDatagram) == nil)
  }

  @Test
  func `strictly drops invalid or non-0x44 0x0180 datagrams before admission`() async throws {
    let invalidFormat = Data([3]) + Data("Bob".utf8) + Data([0x43, 0x44, 0x50, 0x80])
    let malformedSq1 = Data([3]) + Data("Bob".utf8) + Data([0x44, 0x34, 0x50, 0x80]) // rev 3 != 4
    let mcoImageBytes = Data([3]) + Data("Bob".utf8) + Data([0x14, 0, 0, 0, 0])

    for badData in [invalidFormat, malformedSq1, mcoImageBytes] {
      let datagram = ChannelDatagram(
        channelIndex: 0,
        pathLength: 0,
        dataType: MeshSeqTransport.applicationDataType,
        data: badData,
        snr: 0
      )
      #expect(ChannelDatagramRegistry.decode(datagram) == nil)
    }

    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let polling = MessagePollingService(session: session, dataStore: store)
    await polling.startMessageEventMonitoring(radioID: radioID)
    await session.setQueuedMessageResults([
      .channelDatagram(ChannelDatagram(
        channelIndex: 0,
        pathLength: 0,
        dataType: MeshSeqTransport.applicationDataType,
        data: malformedSq1,
        snr: 0
      )),
      .noMoreMessages
    ])
    #expect(try await polling.pollAllMessages() == 0)
    await polling.stopMessageEventMonitoring()
    await session.finishEventStreams()
  }

  @Test
  func `dataField performs Base91 framing without LZ decompression`() throws {
    let unsupportedPayload = Data([0x54, 0x50, 0x01, 60, 4, 1, 0x08])
    let unsupportedText = MeshSeqCodec.textPrefix + Base91.encode(unsupportedPayload)
    #expect(throws: MeshSeqCodecError.unsupported) {
      _ = try MeshSeqCodec.decodeSong(from: unsupportedText)
    }
    let field = try MeshSeqTransport.dataField(text: unsupportedText, senderName: "Ada")
    let expected = ChannelAppDataEnvelope.encode(
      appPayload: Data([MeshSeqCodec.formatByte]) + unsupportedPayload,
      senderName: "Ada"
    )
    #expect(field == expected)
  }
}
