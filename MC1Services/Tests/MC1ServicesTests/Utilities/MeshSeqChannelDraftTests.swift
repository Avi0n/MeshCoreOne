import Foundation
@testable import MC1Services
import Testing

@Suite("MeshSeq Channel Draft Evaluation Tests")
struct MeshSeqChannelDraftTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""

  @Test
  func `evaluates standalone sequence against 163-byte datagram budget`() {
    let draft = ChannelRichDraft.evaluate(
      text: Self.ringtone,
      senderNameByteCount: 5,
      supportsChannelData: true
    )
    guard case let .meshSeq(.datagram(content, byteCount, maxBytes)) = draft else {
      Issue.record("Expected MeshSeq datagram draft")
      return
    }
    #expect(maxBytes == ChannelAppDataEnvelope.maximumChannelDataBytes)
    #expect(byteCount <= maxBytes)
    #expect(draft?.isSendable == true)
    if case let .sequence(summary) = content {
      #expect(summary.isPlayable == true)
    } else {
      Issue.record("Expected sequence content")
    }
  }

  @Test
  func `legacy firmware falls back to groupText when small else requiresChannelDataFirmware`() throws {
    let smallDraft = MeshSeqChannelDraft.evaluate(
      text: Self.ringtone,
      senderNameByteCount: 5,
      supportsChannelData: false
    )
    guard case let .groupText(_, byteCount, maxBytes) = smallDraft else {
      Issue.record("Expected groupText fallback for small sequence")
      return
    }
    #expect(byteCount <= maxBytes)
    #expect(smallDraft?.isSendable == true)

    let bigPayload = Data([0x44, 0x50, 0x01, 60, 4, 118]) + Data(repeating: 0x0B, count: 118)
    let bigText = MeshSeqCodec.textPrefix + Base91.encode(bigPayload)
    #expect(bigText.utf8.count > ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: 5))
    #expect(try MeshSeqTransport.encode(text: bigText, senderName: "Alice", sendTime: 0).count <= 163)

    let needsFirmware = MeshSeqChannelDraft.evaluate(
      text: bigText,
      senderNameByteCount: 5,
      supportsChannelData: false
    )
    guard case let .requiresChannelDataFirmware(content) = needsFirmware else {
      Issue.record("Expected firmware-required draft for >text-cap valid sequence")
      return
    }
    #expect(content != nil)
    #expect(needsFirmware?.isSendable == false)
  }

  @Test
  func `damaged unsupported prose and multi-kilobyte pastes behave safely`() {
    #expect(MeshSeqChannelDraft.evaluate(
      text: "sq1: check this out!",
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)
    #expect(MeshSeqChannelDraft.evaluate(
      text: "sq1:invalid\\",
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)
    #expect(MeshSeqChannelDraft.evaluate(
      text: "sq1:invalid!",
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)
    #expect(MeshSeqChannelDraft.evaluate(
      text: "sq1:hello",
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)
    #expect(MeshSeqChannelDraft.evaluate(
      text: Self.ringtone + ".",
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)
    #expect(MeshSeqChannelDraft.evaluate(
      text: "sq1:" + String(repeating: "\\", count: 2000),
      senderNameByteCount: 5,
      supportsChannelData: true
    ) == nil)

    // Cleaned senderName (>32 chars raw -> truncated to 32 for 0x0180 datagram framing vs full count for groupText).
    let rawDirtySender = String(repeating: "A", count: 40)
    let body = Self.playableBody(messageBytes: 112)
    let text = MeshSeqCodec.textPrefix + Base91.encode(body)
    let datagramDraft = MeshSeqChannelDraft.evaluate(
      text: text,
      senderNameByteCount: rawDirtySender.utf8.count,
      supportsChannelData: true,
      senderName: rawDirtySender
    )
    if case let .datagram(_, byteCount, _) = datagramDraft {
      #expect(byteCount <= ChannelAppDataEnvelope.maximumChannelDataBytes)
    } else {
      Issue.record("Expected datagram draft sized against cleaned 32-char sender name")
    }

    let giant = MeshSeqCodec.textPrefix + Base91.encode(Data(repeating: 0x11, count: 300))
    guard case let .oversized(byteCount, maxBytes) = MeshSeqChannelDraft.evaluate(
      text: giant,
      senderNameByteCount: 5,
      supportsChannelData: true
    ) else {
      Issue.record("Expected oversized short-circuit")
      return
    }
    #expect(byteCount > maxBytes)
  }

  @Test
  func `exact 163 vs 164 wire boundary nil firmware and legacy over-cap sequences`() throws {
    let senderName = "救援隊"
    let senderBytes = senderName.utf8.count
    let text163 = MeshSeqCodec.textPrefix + Base91.encode(Self.playableBody(messageBytes: 138))
    #expect(try MeshSeqTransport.encode(text: text163, senderName: senderName, sendTime: 0).count == 163)

    let exactDraft = ChannelRichDraft.evaluate(
      text: text163,
      senderNameByteCount: senderBytes,
      supportsChannelData: true
    )
    #expect(exactDraft?.isSendable == true)
    #expect(exactDraft?.isOverLimit == false)

    let nilFirmwareDraft = ChannelRichDraft.evaluate(
      text: text163,
      senderNameByteCount: senderBytes,
      supportsChannelData: nil
    )
    if case let .meshSeq(.datagram(_, byteCount, maxBytes)) = nilFirmwareDraft {
      #expect(byteCount == 163)
      #expect(maxBytes == ChannelAppDataEnvelope.maximumChannelDataBytes)
      #expect(nilFirmwareDraft?.isSendable == true)
    } else {
      Issue.record("Expected datagram draft when supportsChannelData is nil")
    }

    let text164 = MeshSeqCodec.textPrefix + Base91.encode(Self.playableBody(messageBytes: 139))
    #expect(try MeshSeqTransport.encode(text: text164, senderName: senderName, sendTime: 0).count == 164)

    let overDraft = ChannelRichDraft.evaluate(
      text: text164,
      senderNameByteCount: senderBytes,
      supportsChannelData: true
    )
    #expect(overDraft?.isSendable == false)
    #expect(overDraft?.isOverLimit == true)

    let legacyOverCap = MeshSeqChannelDraft.evaluate(
      text: text164,
      senderNameByteCount: senderBytes,
      supportsChannelData: false
    )
    guard case .requiresChannelDataFirmware = legacyOverCap else {
      Issue.record("Expected requiresChannelDataFirmware on legacy firmware for >text-cap valid sequence")
      return
    }
    #expect(legacyOverCap?.isSendable == false)
  }

  private static func playableBody(messageBytes: Int) -> Data {
    let lengthBytes: [UInt8] = messageBytes < 128
      ? [UInt8(messageBytes)]
      : [0x80 | UInt8(messageBytes & 0x7F), UInt8(messageBytes >> 7)]
    return Data([0x44, 0x50, 0x11, 60, 81, 1, 0x08, 0x07]) + lengthBytes + Data(repeating: 0x78, count: messageBytes)
  }
}
