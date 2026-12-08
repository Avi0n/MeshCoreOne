import Foundation
@testable import MC1Services
import Testing

@Suite("MCOimg channel draft evaluation")
struct MCOImageChannelDraftTests {
  private let sampleV4WithWhitespace =
    #" im4:S[wr7*}F]C)qzB$geYLC[N;DH"~MdZ4^Vt6D=N7y49>]XBco_wR|x(YYqbUgg4B[^yTy3+T|eLd(wioM?ttPFlwJS,<:BIP#671iF,s/H:SK`ICjcEfRTD5I#i|b&>%uXeKNrp8U~$fCAA"#
  private let sampleV3 = "im3:g/5WjAL`NA"

  @Test
  func `pasted v4 exceeding text cap fits channel datagram budget`() throws {
    let senderName = "TestNode"
    let utf8Count = sampleV4WithWhitespace.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
    #expect(utf8Count > ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: senderName.utf8.count))

    let draft = MCOImageChannelDraft.evaluate(
      text: sampleV4WithWhitespace,
      senderNameByteCount: senderName.utf8.count,
      supportsChannelData: true
    )
    let expectedWireBytes = try MCOImageTransport.encode(
      text: sampleV4WithWhitespace,
      senderName: senderName
    ).count
    #expect(expectedWireBytes <= MCOImageWireBudget.maximumChannelDataBytes)
    guard case let .datagram(content, byteCount, maxBytes) = draft else {
      Issue.record("Expected datagram draft, got \(String(describing: draft))")
      return
    }
    guard case .document = content else {
      Issue.record("Expected v4 document preview")
      return
    }
    #expect(byteCount == expectedWireBytes)
    #expect(maxBytes == MCOImageWireBudget.maximumChannelDataBytes)
    #expect(draft?.isSendable == true)
  }

  @Test
  func `exact 163-byte datagram is sendable and 164-byte datagram is rejected`() throws {
    let senderName = "救援隊"
    let exact = try textWithPayloadSize(163, senderName: senderName)
    let exactDraft = MCOImageChannelDraft.evaluate(
      text: exact,
      senderNameByteCount: senderName.utf8.count,
      supportsChannelData: true
    )
    guard case let .datagram(_, exactBytes, exactMax) = exactDraft else {
      Issue.record("Expected datagram for 163-byte payload")
      return
    }
    #expect(exactBytes == 163)
    #expect(exactMax == 163)
    #expect(exactDraft?.isSendable == true)

    let oversized = try textWithPayloadSize(164, senderName: senderName)
    let oversizedDraft = MCOImageChannelDraft.evaluate(
      text: oversized,
      senderNameByteCount: senderName.utf8.count,
      supportsChannelData: true
    )
    guard case let .datagram(_, overBytes, overMax) = oversizedDraft else {
      Issue.record("Expected datagram for 164-byte payload")
      return
    }
    #expect(overBytes == 164)
    #expect(overMax == 163)
    #expect(oversizedDraft?.isSendable == false)
    #expect(oversizedDraft?.isOverLimit == true)
  }

  @Test
  func `v4 on legacy firmware reports firmware requirement while preserving preview`() {
    let draft = MCOImageChannelDraft.evaluate(
      text: sampleV4WithWhitespace,
      senderNameByteCount: 8,
      supportsChannelData: false
    )
    guard case let .requiresChannelDataFirmware(content) = draft else {
      Issue.record("Expected requiresChannelDataFirmware, got \(String(describing: draft))")
      return
    }
    #expect(content != nil)
    #expect(draft?.isSendable == false)
  }

  @Test
  func `v4 while disconnected evaluates as datagram rather than firmware error`() {
    let draft = MCOImageChannelDraft.evaluate(
      text: sampleV4WithWhitespace,
      senderNameByteCount: 0,
      supportsChannelData: nil
    )
    guard case .datagram = draft else {
      Issue.record("Expected datagram while disconnected, got \(String(describing: draft))")
      return
    }
  }

  @Test
  func `v3 upgrades to datagram with exact subtype byte count when supported`() throws {
    let senderName = "Peer"
    let datagramDraft = MCOImageChannelDraft.evaluate(
      text: sampleV3,
      senderNameByteCount: senderName.utf8.count,
      supportsChannelData: true
    )
    let expectedWireBytes = try MCOImageTransport.encode(text: sampleV3, senderName: senderName).count
    guard case let .datagram(_, byteCount, maxBytes) = datagramDraft else {
      Issue.record("Expected wrapped v3 datagram, got \(String(describing: datagramDraft))")
      return
    }
    #expect(byteCount == expectedWireBytes)
    #expect(maxBytes == MCOImageWireBudget.maximumChannelDataBytes)

    let legacyDraft = MCOImageChannelDraft.evaluate(
      text: sampleV3,
      senderNameByteCount: senderName.utf8.count,
      supportsChannelData: false
    )
    guard case let .groupText(_, textBytes, textMax) = legacyDraft else {
      Issue.record("Expected groupText for v3 without channel data, got \(String(describing: legacyDraft))")
      return
    }
    #expect(textBytes == sampleV3.utf8.count)
    #expect(textMax == ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: senderName.utf8.count))
  }

  @Test(arguments: ["im4:!", "im3:!", "im4:A"])
  func `damaged MCOimg text is never treated as sendable or plain text`(text: String) {
    let draft = MCOImageChannelDraft.evaluate(
      text: text,
      senderNameByteCount: 5,
      supportsChannelData: true
    )
    #expect(draft == .damaged)
    #expect(draft?.isSendable == false)
  }

  @Test(arguments: ["im5:AA", "im12:AB"])
  func `unsupported MCOimg version stays unsupported`(text: String) {
    let draft = MCOImageChannelDraft.evaluate(
      text: text,
      senderNameByteCount: 5,
      supportsChannelData: true
    )
    #expect(draft == .unsupported)
    #expect(draft?.isSendable == false)
  }

  @Test
  func `valid im4 prefix with unsupported inner mode reports unsupported`() {
    let unsupportedModeV4 = "im4:" + MCOImageBase91.encode(Data([0x00, 0x02]))
    let draft = MCOImageChannelDraft.evaluate(
      text: unsupportedModeV4,
      senderNameByteCount: 5,
      supportsChannelData: true
    )
    #expect(draft == .unsupported)
    #expect(draft?.isSendable == false)
  }

  @Test
  func `multi-kilobyte im4 paste short-circuits as oversized without decoding`() {
    let huge = "im4:" + String(repeating: "A", count: 4000)
    let draft = MCOImageChannelDraft.evaluate(
      text: huge,
      senderNameByteCount: 10,
      supportsChannelData: true
    )
    guard case let .oversized(byteCount, maxBytes) = draft else {
      Issue.record("Expected oversized short-circuit, got \(String(describing: draft))")
      return
    }
    #expect(byteCount > maxBytes)
    #expect(maxBytes == MCOImageWireBudget.maximumChannelDataBytes)
    #expect(draft?.previewContent == nil)
    #expect(draft?.isSendable == false)
    #expect(draft?.isOverLimit == true)
  }

  @Test
  func `multi-kilobyte im4 paste on legacy firmware reports firmware requirement without preview`() {
    let huge = "im4:" + String(repeating: "A", count: 4000)
    let draft = MCOImageChannelDraft.evaluate(
      text: huge,
      senderNameByteCount: 10,
      supportsChannelData: false
    )
    #expect(draft == .requiresChannelDataFirmware(content: nil))
    #expect(draft?.previewContent == nil)
    #expect(draft?.isSendable == false)
    #expect(draft?.isOverLimit == false)
  }

  @Test(arguments: [false, nil as Bool?])
  func `multi-kilobyte im3 paste short-circuits against text budget without channel data`(
    supportsChannelData: Bool?
  ) {
    let huge = "im3:" + String(repeating: "A", count: 4000)
    let draft = MCOImageChannelDraft.evaluate(
      text: huge,
      senderNameByteCount: 10,
      supportsChannelData: supportsChannelData
    )
    guard case let .oversized(byteCount, maxBytes) = draft else {
      Issue.record("Expected oversized short-circuit, got \(String(describing: draft))")
      return
    }
    #expect(byteCount == huge.utf8.count)
    #expect(maxBytes == ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: 10))
    #expect(draft?.previewContent == nil)
    #expect(draft?.isSendable == false)
    #expect(draft?.isOverLimit == true)
  }

  @Test
  func `multi-kilobyte im3 paste short-circuits against datagram budget with channel data`() {
    let huge = "im3:" + String(repeating: "A", count: 4000)
    let draft = MCOImageChannelDraft.evaluate(
      text: huge,
      senderNameByteCount: 10,
      supportsChannelData: true
    )
    guard case let .oversized(byteCount, maxBytes) = draft else {
      Issue.record("Expected oversized short-circuit, got \(String(describing: draft))")
      return
    }
    #expect(byteCount > maxBytes)
    #expect(maxBytes == MCOImageWireBudget.maximumChannelDataBytes)
    #expect(draft?.previewContent == nil)
    #expect(draft?.isSendable == false)
    #expect(draft?.isOverLimit == true)
  }

  @Test
  func `negative and extreme senderNameByteCount values are safely clamped`() {
    let negative = MCOImageTransport.framedByteCount(appPayloadByteCount: 10, senderNameByteCount: -5)
    #expect(negative == 11)
    let overflow = MCOImageTransport.framedByteCount(appPayloadByteCount: Int.max, senderNameByteCount: 10)
    #expect(overflow == Int.max)
  }

  @Test(arguments: ["hello", "im4:", "im4: hello", "im on my way", "important:https://example.com"])
  func `ordinary text and prose return nil`(text: String) {
    #expect(MCOImageChannelDraft.evaluate(text: text, senderNameByteCount: 8, supportsChannelData: true) == nil)
  }

  private func textWithPayloadSize(_ size: Int, senderName: String) throws -> String {
    let payload = try MCOImageCodec.channelAppPayload(fromText: sampleV3)
    for count in 1...200 {
      var length = MCOImageBitWriter()
      length.varUint(count)
      let tail = Data([1]) + length.data + Data(repeating: 0x74, count: count)
      let text = try MCOImageCodec.text(fromAppPayload: payload + tail)
      if try MCOImageTransport.encode(text: text, senderName: senderName).count == size { return text }
    }
    throw MCOImageCodecError.damaged
  }
}
