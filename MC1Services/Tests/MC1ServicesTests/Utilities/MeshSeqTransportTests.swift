import Foundation
@testable import MC1Services
import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("MeshSeq Channel Transport Tests")
struct MeshSeqTransportTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
  private static let sendTime: UInt32 = 1_765_200_000

  @Test
  func `encodes and decodes preserving double 0x44 header byte and multi-byte sender`() throws {
    let payload = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "Ada 🎶", sendTime: Self.sendTime)
    let raw = try MeshSeqCodec.rawPayload(fromText: Self.ringtone)
    #expect(raw.first == MeshSeqTransport.formatByte)

    let unwrapped = try #require(ChannelAppDataEnvelope.decode(payload))
    #expect(unwrapped.senderName == "Ada 🎶")
    #expect(unwrapped.appPayload == MeshSeqTransport.applicationPayload(body: raw, sendTime: Self.sendTime))
    #expect(Array(unwrapped.appPayload.dropFirst().prefix(4)) == [0x80, 0xD0, 0x36, 0x69])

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
    #expect(decoded.sendTime == Self.sendTime)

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
    let messageBytes = 147
    let body = Self.playableBody(messageBytes: messageBytes)
    let minimalText = MeshSeqCodec.textPrefix + Base91.encode(body)
    let emptySenderEncoded = try MeshSeqTransport.encode(text: minimalText, senderName: "", sendTime: Self.sendTime)
    #expect(emptySenderEncoded.count == ChannelAppDataEnvelope.maximumChannelDataBytes)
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
    #expect(emptyDecoded.sendTime == Self.sendTime)

    let raw = try MeshSeqCodec.rawPayload(fromText: Self.ringtone)
    let app = MeshSeqTransport.applicationPayload(body: raw, sendTime: 0)
    let name64 = String(repeating: "a", count: MeshSeqTransport.maximumSenderNameBytes)
    let encoded64 = ChannelAppDataEnvelope.encode(appPayload: app, senderName: name64)
    #expect(MeshSeqTransport.decode(ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: encoded64,
      snr: 0
    ))?.senderName == name64)

    let name65 = String(repeating: "b", count: MeshSeqTransport.maximumSenderNameBytes + 1)
    let encoded65 = ChannelAppDataEnvelope.encode(appPayload: app, senderName: name65)
    #expect(MeshSeqTransport.decode(ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: encoded65,
      snr: 0
    )) == nil)

    let cleaned = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "  \(name65)", sendTime: Self.sendTime)
    let cleanedName = try #require(ChannelAppDataEnvelope.decode(cleaned)?.senderName)
    #expect(cleanedName.unicodeScalars.count == MeshSeqTextCleaner.nameMaxCodePoints)

    // Restore 165-byte maximumReceiveChannelDataBytes accept and 166-byte reject boundaries.
    let receive165 = Self.playableBody(messageBytes: 149)
    let packet165 = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: ChannelAppDataEnvelope.encode(
        appPayload: MeshSeqTransport.applicationPayload(body: receive165, sendTime: Self.sendTime),
        senderName: ""
      ),
      snr: 0
    )
    #expect(packet165.data.count == ChannelAppDataEnvelope.maximumReceiveChannelDataBytes)
    #expect(MeshSeqTransport.decode(packet165) != nil)

    let receive166 = Self.playableBody(messageBytes: 150)
    let packet166 = ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: ChannelAppDataEnvelope.encode(
        appPayload: MeshSeqTransport.applicationPayload(body: receive166, sendTime: Self.sendTime),
        senderName: ""
      ),
      snr: 0
    )
    #expect(packet166.data.count == ChannelAppDataEnvelope.maximumReceiveChannelDataBytes + 1)
    #expect(MeshSeqTransport.decode(packet166) == nil)
  }

  private static func playableBody(messageBytes: Int) -> Data {
    let lengthBytes: [UInt8] = messageBytes < 128
      ? [UInt8(messageBytes)]
      : [0x80 | UInt8(messageBytes & 0x7F), UInt8(messageBytes >> 7)]
    return Data([0x44, 0x50, 0x11, 60, 81, 1, 0x08, 0x07]) + lengthBytes + Data(repeating: 0x78, count: messageBytes)
  }

  @Test
  func `strictly drops invalid or non-0x44 0x0180 datagrams before admission`() async throws {
    let invalidFormat = Data([3]) + Data("Bob".utf8) + Data([0x54, 0x80, 0xD0, 0x36, 0x69, 0x44, 0x50, 0x01, 60, 81, 1, 0x08])
    let wrongFormatByteWithValidBody = Data([3]) + Data("Bob".utf8) + Data([0x45, 0x80, 0xD0, 0x36, 0x69, 0x44, 0x50, 0x01, 60, 81, 1, 0x08])
    let legacyPlayableV010 = Data([3]) + Data("Bob".utf8) + Data([0x44, 0x44, 0x50, 0x01, 60, 81, 1, 0x08])
    let malformedSq1 = Data([3]) + Data("Bob".utf8) + Data([0x44, 0x80, 0xD0, 0x36, 0x69, 0x34, 0x50, 0x80])
    let shortTime = Data([3]) + Data("Bob".utf8) + Data([0x44, 0x44, 0x50, 0x80])
    let mcoImageBytes = Data([3]) + Data("Bob".utf8) + Data([0x14, 0, 0, 0, 0])

    for badData in [invalidFormat, wrongFormatByteWithValidBody, legacyPlayableV010, malformedSq1, shortTime, mcoImageBytes] {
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
    let field = try MeshSeqTransport.dataField(text: unsupportedText, senderName: "Ada", sendTime: Self.sendTime)
    let expected = ChannelAppDataEnvelope.encode(
      appPayload: MeshSeqTransport.applicationPayload(body: unsupportedPayload, sendTime: Self.sendTime),
      senderName: "Ada"
    )
    #expect(field == expected)
  }
}
