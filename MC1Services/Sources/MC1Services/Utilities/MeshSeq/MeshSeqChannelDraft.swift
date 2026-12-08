import Foundation

public enum MeshSeqChannelDraft: Sendable, Equatable {
  case datagram(content: MeshSeqContent, byteCount: Int, maxBytes: Int)
  case groupText(content: MeshSeqContent, byteCount: Int, maxBytes: Int)
  case oversized(byteCount: Int, maxBytes: Int)
  case requiresChannelDataFirmware(content: MeshSeqContent?)
  case damaged
  case unsupported

  private static let base91PairChars = 2
  private static let base91MinimumPairBits = 13
  private static let bitsPerByte = 8
  private static let formatHeaderBytes = 1

  public var previewContent: MeshSeqContent? {
    switch self {
    case let .datagram(content, _, _), let .groupText(content, _, _):
      content
    case let .requiresChannelDataFirmware(content):
      content
    case .oversized, .damaged, .unsupported:
      nil
    }
  }

  public var isSendable: Bool {
    switch self {
    case let .datagram(_, byteCount, maxBytes), let .groupText(_, byteCount, maxBytes):
      byteCount <= maxBytes
    case .oversized, .requiresChannelDataFirmware, .damaged, .unsupported:
      false
    }
  }

  public var isOverLimit: Bool {
    switch self {
    case let .datagram(_, byteCount, maxBytes), let .groupText(_, byteCount, maxBytes):
      byteCount > maxBytes
    case .oversized:
      true
    case .requiresChannelDataFirmware, .damaged, .unsupported:
      false
    }
  }

  public static func evaluate(
    text: String,
    senderNameByteCount: Int,
    supportsChannelData: Bool?
  ) -> MeshSeqChannelDraft? {
    guard let parsed = MeshSeqCodec.parseStandalone(in: text) else { return nil }
    guard let cleanedBody = parsed.cleanedBody else { return .damaged }

    let safeNameBytes = max(0, senderNameByteCount)
    let bodyCharCount = cleanedBody.utf8.count
    if bodyCharCount > MeshSeqCodec.maximumInspectableBodyChars {
      return evaluateOversized(
        bodyCharCount: bodyCharCount,
        senderNameByteCount: safeNameBytes,
        supportsChannelData: supportsChannelData
      )
    }

    let rawPayload: Data
    do {
      rawPayload = try Base91.decode(cleanedBody)
      guard !rawPayload.isEmpty else { return .damaged }
    } catch {
      return .damaged
    }

    let canonical = MeshSeqCodec.textPrefix + Base91.encode(rawPayload)
    let summary: MeshSeqSummary
    do {
      summary = try MeshSeqV4Decoder.decodeSummary(from: rawPayload, canonicalText: canonical)
    } catch MeshSeqCodecError.unsupported {
      return .unsupported
    } catch {
      return .damaged
    }

    let content = MeshSeqContent.sequence(summary)
    if supportsChannelData == false {
      let maxTextBytes = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: safeNameBytes)
      let canonicalBytes = canonical.utf8.count
      if canonicalBytes <= maxTextBytes {
        return .groupText(content: content, byteCount: canonicalBytes, maxBytes: maxTextBytes)
      }
      return .requiresChannelDataFirmware(content: content)
    }

    let wireBytes = ChannelAppDataEnvelope.framedByteCount(
      appPayloadByteCount: formatHeaderBytes + rawPayload.count,
      senderNameByteCount: safeNameBytes
    )
    return .datagram(
      content: content,
      byteCount: wireBytes,
      maxBytes: ChannelAppDataEnvelope.maximumChannelDataBytes
    )
  }

  private static func evaluateOversized(
    bodyCharCount: Int,
    senderNameByteCount: Int,
    supportsChannelData: Bool?
  ) -> MeshSeqChannelDraft {
    let pairs = bodyCharCount / base91PairChars
    let (bits, bitsOverflow) = pairs.multipliedReportingOverflow(by: base91MinimumPairBits)
    let lowerBoundBytes = bitsOverflow ? Int.max : (bits / bitsPerByte)
    let payloadLowerBound = lowerBoundBytes == Int.max ? Int.max : lowerBoundBytes + formatHeaderBytes
    let wireLowerBound = ChannelAppDataEnvelope.framedByteCount(
      appPayloadByteCount: payloadLowerBound,
      senderNameByteCount: senderNameByteCount
    )
    if supportsChannelData == false, wireLowerBound <= ChannelAppDataEnvelope.maximumChannelDataBytes {
      return .requiresChannelDataFirmware(content: nil)
    }
    return .oversized(
      byteCount: wireLowerBound,
      maxBytes: ChannelAppDataEnvelope.maximumChannelDataBytes
    )
  }
}
