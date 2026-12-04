import Foundation

/// Dispatches the two text envelopes without conflating their Base91 input layers.
public enum MCOImageCodec {
  public static let v3Subtype: UInt8 = 0x13
  public static let v4Subtype: UInt8 = 0x14
  private static let v3Version = 3
  private static let v4Version = 4
  private static let maximumVersionDigits = 2
  private static let textPrefixLength = 2
  private static let subtype: UInt8 = 1
  private static let versionMask: UInt8 = 0x0F
  private static let subtypeShift = 4

  private static let asciiZero: UInt8 = 0x30
  private static let asciiNine: UInt8 = 0x39

  public static func isMCOImageText(_ text: String) -> Bool {
    parsePrefix(in: text) != nil
  }

  /// `im4:` text, which a channel sends as group data. `im3:` goes out as group text.
  public static func isChannelDataText(_ text: String) -> Bool {
    parsePrefix(in: text)?.version == v4Version
  }

  public static func content(from text: String) -> MCOImageContent? {
    guard let parsed = parsePrefix(in: text) else { return nil }
    guard parsed.version == v3Version || parsed.version == v4Version else { return .unsupported }
    do {
      return try decodeForChannel(version: parsed.version, body: parsed.body).content
    } catch MCOImageCodecError.unsupported {
      return .unsupported
    } catch {
      return .damaged
    }
  }

  public static func text(fromAppPayload payload: Data) throws -> String {
    guard let header = payload.first, header >> subtypeShift == subtype else {
      throw MCOImageCodecError.damaged
    }
    let version = header & versionMask
    let bytes = header == v4Subtype ? Data(payload.dropFirst()) : payload
    return "im\(version):" + MCOImageBase91.encode(bytes)
  }

  public static func appPayload(fromText text: String) throws -> Data {
    guard let parsed = parsePrefix(in: text) else {
      throw MCOImageCodecError.damaged
    }
    return try appPayload(version: parsed.version, body: parsed.body)
  }

  static func parsePrefix(in text: String) -> (trimmed: Substring, version: Int, body: Substring)? {
    let trimmed = trimmedSlice(text)
    guard trimmed.hasPrefix("im"), let colon = trimmed.firstIndex(of: ":") else { return nil }
    let digits = trimmed[trimmed.index(trimmed.startIndex, offsetBy: textPrefixLength)..<colon]
    guard !digits.isEmpty, digits.count <= maximumVersionDigits,
          digits.utf8.allSatisfy({ $0 >= asciiZero && $0 <= asciiNine }),
          let version = Int(digits), (0...Int(versionMask)).contains(version) else { return nil }
    let body = trimmed[trimmed.index(after: colon)...]
    guard MCOImageBase91.isEncodedText(body) else { return nil }
    return (trimmed: trimmed, version: version, body: body)
  }

  static func decodeForChannel(version: Int, body: Substring) throws -> (content: MCOImageContent, rawPayload: Data) {
    guard version == v3Version || version == v4Version else { throw MCOImageCodecError.unsupported }
    let payload = try appPayload(version: version, body: body)
    let decodedBody = Data(payload.dropFirst())
    switch version {
    case v3Version:
      return try (.raster(MCOImageV3Codec.decodeBody(decodedBody)), payload)
    case v4Version:
      return try (.document(MCOImageV4Codec.decodeBody(decodedBody)), payload)
    default:
      throw MCOImageCodecError.unsupported
    }
  }

  private static func appPayload(version: Int, body: Substring) throws -> Data {
    let decoded = try MCOImageBase91.decode(body)
    guard !decoded.isEmpty else { throw MCOImageCodecError.damaged }
    if version == v4Version { return Data([v4Subtype]) + decoded }
    guard decoded.first == (subtype << subtypeShift | UInt8(version)) else {
      throw MCOImageCodecError.damaged
    }
    return decoded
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

  public static func refreshNonce(in text: String) throws -> String {
    var payload = try appPayload(fromText: text)
    guard payload.count > 1 else { throw MCOImageCodecError.damaged }
    let previous = payload[1]
    payload[1] = UInt8.random(in: .min ... .max)
    // A repeated nonce would rebuild the replaced row's data field and merge into it.
    if payload[1] == previous { payload[1] &+= 1 }
    return try self.text(fromAppPayload: payload)
  }

  public static func channelAppPayload(fromText text: String) throws -> Data {
    let payload = try appPayload(fromText: text)
    let body = Data(payload.dropFirst())
    switch payload.first {
    case v3Subtype: return try Data([v4Subtype]) + MCOImageV4Codec.wrappingV3Body(body)
    case v4Subtype:
      _ = try MCOImageV4Codec.decodeBody(body)
      return payload
    default: throw MCOImageCodecError.unsupported
    }
  }
}
