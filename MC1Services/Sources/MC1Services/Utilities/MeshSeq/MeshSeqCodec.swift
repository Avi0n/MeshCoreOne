import Foundation

public enum MeshSeqCodec: Sendable {
  public static let textPrefix = "sq1:"
  public static let formatByte: UInt8 = 0x44
  public static let maximumInspectableBodyChars = 240
  private static let asciiSpace: UInt8 = 0x20
  private static let revisionShift = 4

  public static func isMeshSeqText(_ text: String) -> Bool {
    parseStandalone(in: text) != nil
  }

  public static func content(from text: String) -> MeshSeqContent? {
    guard let parsed = parseStandalone(in: text) else { return nil }
    guard let body = parsed.cleanedBody,
          let rawPayload = try? Base91.decode(body),
          !rawPayload.isEmpty else {
      return .damaged
    }
    let canonical = textPrefix + Base91.encode(rawPayload)
    do {
      let summary = try MeshSeqV4Decoder.decodeSummary(from: rawPayload, canonicalText: canonical)
      return .sequence(summary)
    } catch MeshSeqCodecError.unsupported {
      return .unsupported
    } catch {
      return .damaged
    }
  }

  /// Fast O(payload bytes) extraction of the optional Type 7 message without LZ decompression.
  public static func extractTitleMessage(from text: String) -> String? {
    guard let rawPayload = try? rawPayload(fromText: text) else { return nil }
    return MeshSeqV4Decoder.extractTitleMessage(from: rawPayload)
  }

  public static func canonicalText(from text: String) throws -> String {
    let raw = try validatedRawPayload(fromText: text)
    return textPrefix + Base91.encode(raw)
  }

  /// Returns `nil` for non-`sq1:` text; otherwise whether the canonical `sq1:` string fits `maxBytes`.
  public static func unicastDraftCanSend(_ text: String, maxBytes: Int) -> Bool? {
    guard let parsed = parseStandalone(in: text) else { return nil }
    guard let body = parsed.cleanedBody,
          body.utf8.count <= maximumInspectableBodyChars,
          let raw = try? Base91.decode(body),
          !raw.isEmpty,
          (try? MeshSeqV4Decoder.decode(
            payload: raw,
            maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
          )) != nil else {
      return false
    }
    return (textPrefix + Base91.encode(raw)).utf8.count <= maxBytes
  }

  /// Base91-only extraction of raw `sq1` bytes (no `MeshSeqV4Decoder` invocation).
  public static func rawPayload(fromText text: String) throws -> Data {
    guard let parsed = parseStandalone(in: text),
          let body = parsed.cleanedBody,
          let raw = try? Base91.decode(body),
          !raw.isEmpty else {
      throw MeshSeqCodecError.damaged
    }
    return raw
  }

  public static func appPayload(fromText text: String) throws -> Data {
    let raw = try rawPayload(fromText: text)
    return Data([formatByte]) + raw
  }

  public static func text(fromAppPayload payload: Data) throws -> String {
    guard payload.first == formatByte else {
      throw MeshSeqCodecError.damaged
    }
    let body = Data(payload.dropFirst())
    guard !body.isEmpty else {
      throw MeshSeqCodecError.damaged
    }
    return textPrefix + Base91.encode(body)
  }

  public static func decodeSong(from text: String) throws -> MeshSeqSong {
    let raw = try rawPayload(fromText: text)
    return try MeshSeqV4Decoder.decode(payload: raw)
  }

  public static func decodeSong(fromPayload payload: Data) throws -> MeshSeqSong {
    try MeshSeqV4Decoder.decode(payload: payload)
  }

  public static func validatedRawPayload(fromText text: String) throws -> Data {
    let raw = try rawPayload(fromText: text)
    _ = try MeshSeqV4Decoder.decode(
      payload: raw,
      maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
    )
    return raw
  }

  struct ParsedStandalone {
    let cleanedBody: String?
  }

  static func parseStandalone(in text: String) -> ParsedStandalone? {
    let trimmed = trimmedSlice(text)
    guard trimmed.hasPrefix(textPrefix) else { return nil }
    let rawBody = trimmed[trimmed.index(trimmed.startIndex, offsetBy: textPrefix.count)...]
    guard !rawBody.isEmpty else { return nil }

    let hasASCIISpace = rawBody.utf8.contains(asciiSpace)
    let cleaned = MeshSeqTextCleaner.cleanText(String(rawBody))
    guard !cleaned.isEmpty else { return nil }

    if hasASCIISpace {
      guard cleaned.utf8.count <= maximumInspectableBodyChars,
            Base91.isEncodedText(cleaned[...]),
            let raw = try? Base91.decode(cleaned),
            !raw.isEmpty,
            (try? MeshSeqV4Decoder.decode(
              payload: raw,
              maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
            )) != nil else {
        return nil
      }
      return ParsedStandalone(cleanedBody: cleaned)
    }

    guard Base91.isEncodedText(cleaned[...]) else {
      return ParsedStandalone(cleanedBody: nil)
    }
    return ParsedStandalone(cleanedBody: cleaned)
  }

  private static func trimmedSlice(_ text: String) -> Substring {
    var start = text.startIndex
    var end = text.endIndex
    while start < end, text[start].unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) {
      start = text.index(after: start)
    }
    while end > start {
      let before = text.index(before: end)
      if text[before].unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) {
        end = before
      } else {
        break
      }
    }
    return text[start..<end]
  }
}
