import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("RxLogSearch")
struct RxLogSearchTests {
  @Test
  func `empty and whitespace-only queries are empty and match everything`() {
    let entry = makeDTO(packetPayload: Data([0x01]), decodedText: "hello")
    for text in ["", "   ", "\t\n"] {
      let search = RxLogSearch(text: text)
      #expect(search.isEmpty)
      #expect(search.matches(entry))
    }
  }

  @Test
  func `matches text, channel, contact name, payload type, and packet hash prefix`() {
    let text = makeDTO(packetPayload: Data([0x31]), decodedText: "weather report")
    let channel = makeDTO(packetPayload: Data([0x32]), channelName: "Ops")
    let named = makeDTO(packetPayload: Data([0x33]), fromContactName: "Casey")
    let ack = makeDTO(payloadType: .ack, packetPayload: Data([0x34, 0x56]))
    let entries = [text, channel, named, ack]

    #expect(entries.filter { RxLogSearch(text: "weather").matches($0) }.map(\.id) == [text.id])
    #expect(entries.filter { RxLogSearch(text: "ops").matches($0) }.map(\.id) == [channel.id])
    #expect(entries.filter { RxLogSearch(text: "casey").matches($0) }.map(\.id) == [named.id])
    #expect(entries.filter { RxLogSearch(text: "ACK").matches($0) }.map(\.id) == [ack.id])

    let hashPrefix = String(ack.packetHash.prefix(6))
    for other in [text, channel, named] {
      #expect(other.packetHash.hasPrefix(hashPrefix) == false)
    }
    #expect(entries.filter { RxLogSearch(text: hashPrefix).matches($0) }.map(\.id) == [ack.id])
  }

  @Test
  func `matches 1, 2, and 3-byte path hop prefixes without saved contacts`() {
    let hopAA = makeDTO(pathLength: 0x01, pathNodes: [0xAA], packetPayload: Data([0x01]))
    let hopAA11 = makeDTO(pathLength: 0x41, pathNodes: [0xAA, 0x11], packetPayload: Data([0x02]))
    let hopBBAA = makeDTO(pathLength: 0x41, pathNodes: [0xBB, 0xAA], packetPayload: Data([0x03]))
    let hopAA1122 = makeDTO(pathLength: 0x81, pathNodes: [0xAA, 0x11, 0x22], packetPayload: Data([0x04]))
    let hopCC = makeDTO(pathLength: 0x01, pathNodes: [0xCC], packetPayload: Data([0x05]))
    let entries = [hopAA, hopAA11, hopBBAA, hopAA1122, hopCC]
    for entry in entries {
      #expect(entry.packetHash.lowercased().hasPrefix("aa") == false)
    }

    #expect(Set(entries.filter { RxLogSearch(text: "aa").matches($0) }.map(\.id)) == Set([hopAA.id, hopAA11.id, hopAA1122.id]))
    #expect(Set(entries.filter { RxLogSearch(text: "AA1").matches($0) }.map(\.id)) == Set([hopAA11.id, hopAA1122.id]))
    #expect(Set(entries.filter { RxLogSearch(text: "aa11").matches($0) }.map(\.id)) == Set([hopAA11.id, hopAA1122.id]))
    #expect(entries.filter { RxLogSearch(text: "AA1122").matches($0) }.map(\.id) == [hopAA1122.id])
    #expect(Set(entries.filter { RxLogSearch(text: "  AA11\n").matches($0) }.map(\.id)) == Set([hopAA11.id, hopAA1122.id]))
  }

  @Test
  func `matches trace targets, direct-message endpoints, and advert public keys by hex prefix`() {
    let trace2Payload = Data(repeating: 0, count: 8) + Data([0x01, 0xAB, 0xCD, 0x12, 0x34])
    let trace2 = makeDTO(
      payloadType: .trace,
      pathLength: 0x01,
      pathNodes: [0xDE],
      packetPayload: trace2Payload
    )
    let trace4Payload = Data(repeating: 0, count: 8) + Data([0x02, 0x77, 0x88, 0x99, 0x00])
    let trace4 = makeDTO(
      payloadType: .trace,
      pathLength: 0x01,
      pathNodes: [0xDE],
      packetPayload: trace4Payload
    )
    let direct = makeDTO(
      routeType: .direct,
      payloadType: .textMessage,
      packetPayload: Data([0xEF, 0xDE, 0x00, 0x00])
    )
    let advert = makeDTO(
      payloadType: .advert,
      packetPayload: Data([0x9A, 0xBC, 0xDE]) + Data(repeating: 0, count: 29)
    )
    let entries = [trace2, trace4, direct, advert]
    for entry in entries {
      let hash = entry.packetHash.lowercased()
      #expect(hash.hasPrefix("ab") == false)
      #expect(hash.hasPrefix("77") == false)
      #expect(hash.hasPrefix("de") == false)
      #expect(hash.hasPrefix("ef") == false)
      #expect(hash.hasPrefix("9a") == false)
    }

    #expect(entries.filter { RxLogSearch(text: "ab").matches($0) }.map(\.id) == [trace2.id])
    #expect(entries.filter { RxLogSearch(text: "abcd").matches($0) }.map(\.id) == [trace2.id])
    #expect(entries.filter { RxLogSearch(text: "778899").matches($0) }.map(\.id) == [trace4.id])
    #expect(entries.filter { RxLogSearch(text: "de").matches($0) }.map(\.id) == [direct.id])
    #expect(entries.filter { RxLogSearch(text: "ef").matches($0) }.map(\.id) == [direct.id])
    #expect(entries.filter { RxLogSearch(text: "9abc").matches($0) }.map(\.id) == [advert.id])
  }

  @Test
  func `matches saved contact names across hops, DM endpoints, 4-byte trace targets, and adverts`() {
    let aliceKey = Data([0xAA, 0x11, 0x33, 0x44]) + Data(repeating: 0x01, count: 28)
    let twinKey = Data([0xAA, 0x22, 0x55, 0x66]) + Data(repeating: 0x02, count: 28)
    let nodeNames: [Data: String] = [
      Data([0xAA, 0x11]): "Alice",
      Data([0xAA, 0x11, 0x33]): "Alice",
      Data([0xAA, 0x22]): "Twin",
      Data([0xAA, 0x22, 0x55]): "Twin",
    ]
    #expect(aliceKey.prefix(1) == twinKey.prefix(1))

    let aliceHop = makeDTO(pathLength: 0x41, pathNodes: [0xAA, 0x11], packetPayload: Data([0x01]))
    let ambiguous1Byte = makeDTO(pathLength: 0x01, pathNodes: [0xAA], packetPayload: Data([0x02]))
    let aliceAdvert = makeDTO(payloadType: .advert, packetPayload: aliceKey)
    let aliceTrace = makeDTO(
      payloadType: .trace,
      pathLength: 0x01,
      pathNodes: [0x01],
      packetPayload: Data(repeating: 0, count: 8) + Data([0x02, 0xAA, 0x11, 0x33, 0x44])
    )
    let directToAlice = makeDTO(
      routeType: .direct,
      payloadType: .textMessage,
      packetPayload: Data([0xBB, 0x99, 0x00, 0x00])
    )
    let aliceDMNames = nodeNames.merging([Data([0xBB]): "Alice"]) { current, _ in current }
    let entries = [aliceHop, ambiguous1Byte, aliceAdvert, aliceTrace, directToAlice]

    let search = RxLogSearch(text: "ali", nodeNames: aliceDMNames)
    #expect(
      Set(entries.filter { search.matches($0) }.map(\.id))
        == Set([aliceHop.id, aliceAdvert.id, aliceTrace.id, directToAlice.id])
    )
    #expect(search.matches(ambiguous1Byte) == false)
  }

  private func makeDTO(
    routeType: RouteType = .flood,
    payloadType: PayloadType = .unknown,
    pathLength: UInt8 = 0,
    pathNodes: [UInt8] = [],
    packetPayload: Data = Data(),
    channelName: String? = nil,
    fromContactName: String? = nil,
    decodedText: String? = nil
  ) -> RxLogEntryDTO {
    let parsed = ParsedRxLogData(
      snr: nil,
      rssi: nil,
      rawPayload: packetPayload,
      routeType: routeType,
      payloadType: payloadType,
      payloadVersion: 0,
      payloadTypeBits: payloadType.rawValue & 0x0F,
      transportCode: nil,
      pathLength: pathLength,
      pathNodes: pathNodes,
      packetPayload: packetPayload
    )
    return RxLogEntryDTO(
      radioID: UUID(),
      from: parsed,
      channelName: channelName,
      fromContactName: fromContactName,
      decodedText: decodedText
    )
  }
}
