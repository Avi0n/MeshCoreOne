import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("MCOimg channel transport")
struct MCOImageTransportTests {
  private let appPayload = Data(base64Encoded: "E3oBjQBCvgE=")!

  private func datagram(
    payload: Data? = nil,
    name: String = "Peer:名",
    channelIndex: UInt8 = 2,
    dataType: UInt16 = MCOImageTransport.applicationDataType
  ) -> ChannelDatagram {
    let nameBytes = Data(name.utf8)
    return ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 0,
      dataType: dataType,
      data: payload ?? Data([UInt8(nameBytes.count)]) + nameBytes + appPayload,
      snr: 4.5
    )
  }

  @Test
  func `registered envelope preserves sender and v3 text representation`() throws {
    let image = try #require(MCOImageTransport.decode(datagram()))
    #expect(image.senderName == "Peer:名")
    #expect(image.text == "im3:g/5WjAL`NA")
    #expect(try MCOImageCodec.appPayload(fromText: image.text) == appPayload)
  }

  @Test
  func `v4 text omits subtype byte and unknown MCOimg versions survive for placeholders`() throws {
    for version: UInt8 in [0x14, 0x15] {
      let payload = Data([0, version, 0, 0])
      let image = try #require(MCOImageTransport.decode(datagram(payload: payload)))
      #expect(image.text.hasPrefix(version == 0x14 ? "im4:" : "im5:"))
      #expect(try MCOImageCodec.appPayload(fromText: image.text) == Data([version, 0, 0]))
    }
  }

  @Test
  func `complete binary envelope accepts up to 165-byte firmware receive limit and rejects 166`() throws {
    let name163 = String(repeating: "a", count: 153)
    let exact163 = Data([0x99, 0x01]) + Data(name163.utf8) + appPayload
    #expect(exact163.count == ChannelAppDataEnvelope.maximumChannelDataBytes)
    #expect(try #require(MCOImageTransport.decode(datagram(payload: exact163))).senderName == name163)

    let name164 = String(repeating: "b", count: 154)
    let exact164 = Data([0x9A, 0x01]) + Data(name164.utf8) + appPayload
    #expect(exact164.count == 164)
    #expect(try #require(MCOImageTransport.decode(datagram(payload: exact164))).senderName == name164)

    let name165 = String(repeating: "c", count: 155)
    let exact165 = Data([0x9B, 0x01]) + Data(name165.utf8) + appPayload
    #expect(exact165.count == ChannelAppDataEnvelope.maximumReceiveChannelDataBytes)
    #expect(try #require(MCOImageTransport.decode(datagram(payload: exact165))).senderName == name165)

    #expect(MCOImageTransport.decode(datagram(payload: exact165 + Data([0]))) == nil)
  }

  @Test
  func `other namespaces and subtypes are ignored`() {
    #expect(MCOImageTransport.decode(datagram(dataType: 0x0121)) == nil)
    #expect(MCOImageTransport.decode(datagram(payload: Data([0, 0x31, 0]))) == nil)
  }

  @Test(arguments: [
    Data(), Data([0x80]), Data([0x80, 0x00, 0x13]),
    Data([0x81, 0x80, 0x80, 0x80, 0x80, 0, 0x13]),
    Data([3, 0x61, 0x62]), Data([1, 0xFF, 0x13]), Data([0])
  ])
  func `damaged sender envelopes do not become text messages`(payload: Data) {
    #expect(MCOImageTransport.decode(datagram(payload: payload)) == nil)
  }

  @Test
  func `duplicate window is scoped to radio channel and exact nonce and expires`() {
    let radioID = UUID()
    let time = Date(timeIntervalSince1970: 100)
    var duplicates = MCOImageDatagramDuplicates()
    let packet = datagram()
    let sameRadio = duplicates.admit(packet, radioID: radioID, receivedAt: time)
    let repeatPacket = duplicates.admit(packet, radioID: radioID, receivedAt: time.addingTimeInterval(1))
    let otherRadio = duplicates.admit(packet, radioID: UUID(), receivedAt: time.addingTimeInterval(2))
    let otherChannel = duplicates.admit(datagram(channelIndex: 3), radioID: radioID, receivedAt: time.addingTimeInterval(3))
    var newNonce = packet.data
    newNonce[newNonce.startIndex + 1 + "Peer:名".utf8.count + 1] ^= 1
    let changedNonce = duplicates.admit(datagram(payload: newNonce), radioID: radioID, receivedAt: time.addingTimeInterval(4))
    let expired = duplicates.admit(packet, radioID: radioID, receivedAt: time.addingTimeInterval(MCOImageDatagramDuplicates.lifetime))
    #expect(sameRadio)
    #expect(!repeatPacket)
    #expect(otherRadio)
    #expect(otherChannel)
    #expect(changedNonce)
    #expect(expired)
  }

  @Test
  func `duplicate window evicts old entries at capacity`() {
    let radioID = UUID()
    let time = Date()
    var duplicates = MCOImageDatagramDuplicates()
    for nonce in 0...MCOImageDatagramDuplicates.capacity {
      let packet = datagram(payload: Data([0, 0x13, UInt8(nonce)]))
      let admitted = duplicates.admit(packet, radioID: radioID, receivedAt: time)
      #expect(admitted)
    }
    let evicted = duplicates.admit(datagram(payload: Data([0, 0x13, 0])), radioID: radioID, receivedAt: time)
    #expect(evicted)
  }

  private actor Receipt {
    var received: [(ChannelDatagram, DeliveryContext)] = []

    func record(_ packet: ChannelDatagram, context: DeliveryContext) {
      received.append((packet, context))
    }
  }

  @Test
  func `initial sync admits MCOimg datagrams while continuing to drain unknown application data`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let polling = MessagePollingService(session: session, dataStore: store)
    let receipt = Receipt()
    await polling.setChannelDatagramHandler { packet, _, _, context, _, _, _ in
      await receipt.record(packet, context: context)
    }
    await polling.startMessageEventMonitoring(radioID: radioID)
    let packet = datagram()
    await session.setQueuedMessageResults([
      .channelDatagram(datagram(dataType: 0xFFFF)), .channelDatagram(packet),
      .channelDatagram(packet), .noMoreMessages
    ])
    #expect(try await polling.pollAllMessages() == 1)
    let received = await receipt.received
    #expect(received.count == 1)
    #expect(received.first?.0 == packet)
    guard case .initialSync = received.first?.1 else {
      Issue.record("Datagram must retain initial-sync delivery context")
      return
    }
    await polling.stopMessageEventMonitoring()
    await session.finishEventStreams()
  }

  @Test
  func `live receipt subscribes to channel datagrams and retains delivery context`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let session = MockMeshCoreSession()
    let polling = MessagePollingService(session: session, dataStore: store)
    let receipt = Receipt()
    await polling.setChannelDatagramHandler { packet, _, _, context, _, _, _ in
      await receipt.record(packet, context: context)
    }
    await polling.startMessageEventMonitoring(radioID: radioID)
    try await waitUntil("poller should subscribe") { await session.eventSubscriptionCount == 1 }
    await session.yieldEvent(.channelDataReceived(datagram()))
    try await waitUntil("datagram should reach handler") { await receipt.received.count == 1 }
    guard case .live = await receipt.received.first?.1 else {
      Issue.record("Datagram must retain live delivery context")
      return
    }
    await polling.clearMessageHandlers()
    #expect(await !polling.hasMessageHandlersWired)
    await polling.stopMessageEventMonitoring()
    await session.finishEventStreams()
  }
}
