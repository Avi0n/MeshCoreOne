import Foundation

/// Channel-composer evaluation of pasted or composed MCOimg text.
public enum MCOImageChannelDraft: Sendable, Equatable {
  case datagram(content: MCOImageContent, byteCount: Int, maxBytes: Int)
  case groupText(content: MCOImageContent, byteCount: Int, maxBytes: Int)
  case oversized(byteCount: Int, maxBytes: Int)
  case requiresChannelDataFirmware(content: MCOImageContent?)
  case damaged
  case unsupported

  private static let v3Version = 3
  private static let v4Version = 4
  /// Bounds synchronous Base91 + V3/V4 decoding on `@MainActor`.
  /// 165 binary bytes encodes to at most 204 Base91 chars, so anything past 240 chars cannot fit.
  private static let maximumInspectableBodyChars = 240
  private static let base91PairChars = 2
  private static let base91MinimumPairBits = 13
  private static let bitsPerByte = 8
  private static let v4SubtypeHeaderBytes = 1

  public var previewContent: MCOImageContent? {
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
  ) -> MCOImageChannelDraft? {
    guard let parsed = MCOImageCodec.parsePrefix(in: text) else { return nil }
    guard parsed.version == v3Version || parsed.version == v4Version else { return .unsupported }

    let safeNameBytes = max(0, senderNameByteCount)
    let bodyCharCount = parsed.body.utf8.count
    if bodyCharCount > maximumInspectableBodyChars {
      return evaluateOversized(
        version: parsed.version,
        trimmedUTF8Count: parsed.trimmed.utf8.count,
        bodyCharCount: bodyCharCount,
        senderNameByteCount: safeNameBytes,
        supportsChannelData: supportsChannelData
      )
    }

    let decoded: (content: MCOImageContent, rawPayload: Data)
    do {
      decoded = try MCOImageCodec.decodeForChannel(version: parsed.version, body: parsed.body)
    } catch MCOImageCodecError.unsupported {
      return .unsupported
    } catch {
      return .damaged
    }

    if parsed.version == v4Version {
      if supportsChannelData == false {
        return .requiresChannelDataFirmware(content: decoded.content)
      }
      let wireBytes = MCOImageTransport.framedByteCount(
        appPayloadByteCount: decoded.rawPayload.count,
        senderNameByteCount: safeNameBytes
      )
      return .datagram(
        content: decoded.content,
        byteCount: wireBytes,
        maxBytes: MCOImageWireBudget.maximumChannelDataBytes
      )
    }

    if supportsChannelData == true, case let .raster(image) = decoded.content {
      let wrappedBody = MCOImageV4Codec.wrappingV3Body(Data(decoded.rawPayload.dropFirst()), image: image)
      let wireBytes = MCOImageTransport.framedByteCount(
        appPayloadByteCount: v4SubtypeHeaderBytes + wrappedBody.count,
        senderNameByteCount: safeNameBytes
      )
      return .datagram(
        content: decoded.content,
        byteCount: wireBytes,
        maxBytes: MCOImageWireBudget.maximumChannelDataBytes
      )
    }

    return .groupText(
      content: decoded.content,
      byteCount: parsed.trimmed.utf8.count,
      maxBytes: ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: safeNameBytes)
    )
  }

  private static func evaluateOversized(
    version: Int,
    trimmedUTF8Count: Int,
    bodyCharCount: Int,
    senderNameByteCount: Int,
    supportsChannelData: Bool?
  ) -> MCOImageChannelDraft {
    if version == v4Version, supportsChannelData == false {
      return .requiresChannelDataFirmware(content: nil)
    }
    if version == v3Version, supportsChannelData != true {
      return .oversized(
        byteCount: trimmedUTF8Count,
        maxBytes: ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: senderNameByteCount)
      )
    }
    let pairs = bodyCharCount / base91PairChars
    let (bits, bitsOverflow) = pairs.multipliedReportingOverflow(by: base91MinimumPairBits)
    let lowerBoundBytes = bitsOverflow ? Int.max : (bits / bitsPerByte)
    let payloadLowerBound = version == v4Version
      ? (lowerBoundBytes == Int.max ? Int.max : lowerBoundBytes + v4SubtypeHeaderBytes)
      : lowerBoundBytes
    let wireLowerBound = MCOImageTransport.framedByteCount(
      appPayloadByteCount: payloadLowerBound,
      senderNameByteCount: senderNameByteCount
    )
    return .oversized(
      byteCount: wireLowerBound,
      maxBytes: MCOImageWireBudget.maximumChannelDataBytes
    )
  }
}
