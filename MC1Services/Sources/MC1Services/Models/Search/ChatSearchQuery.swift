import Foundation

public struct ChatSearchQuery: Sendable, Equatable, Hashable {
  public static let maxRawLength = 200
  public static let maxTokens = 8
  public static let maxSQLFilterTokens = 4
  static let maxMECPDecodeBytes = 512

  public let tokens: [String]

  public var isEmpty: Bool {
    tokens.isEmpty
  }

  public var sqlFilterTokens: [String] {
    let normalizedTokens = tokens.map { token -> String in
      if token.hasPrefix("@"), token.count > 1 {
        return String(token.dropFirst())
      }
      return token
    }
    return Array(normalizedTokens.sorted { $0.count > $1.count }.prefix(Self.maxSQLFilterTokens))
  }

  public init(rawQuery: String) {
    let bounded = String(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxRawLength))
    guard !bounded.isEmpty else {
      tokens = []
      return
    }
    var seen: Set<String> = []
    var collected: [String] = []
    for part in bounded.split(whereSeparator: \.isWhitespace) {
      let token = String(part)
      let lowered = token.lowercased()
      guard seen.insert(lowered).inserted else { continue }
      collected.append(token)
      if collected.count == Self.maxTokens { break }
    }
    tokens = collected
  }

  public static func normalizeSearchableText(_ raw: String) -> String {
    let parsed = raw.contains(MeshSeqCodec.textPrefix) ? MeshSeqCodec.parseChatMessage(raw) : nil
    return normalizeSearchableText(raw, parsed: parsed)
  }

  private static func normalizeSearchableText(
    _ raw: String,
    parsed: MeshSeqChatMessageParse?
  ) -> String {
    let result: String
    if let parsed {
      if parsed.isPureSequenceMessage {
        return MeshSeqCodec.displaySummaryText(for: raw, parsed: parsed, fallbackTitle: "♪")
          .trimmingCharacters(in: .whitespacesAndNewlines)
      }
      result = MeshSeqCodec.displaySummaryText(for: raw, parsed: parsed, fallbackTitle: "♪")
    } else if raw.utf8.count <= maxMECPDecodeBytes, MECPCatalog.canRead(raw) {
      return MECPCatalog.displayText(raw)
    } else {
      result = raw
    }

    return normalizeInlineTokens(in: result)
  }

  private static func normalizeInlineTokens(in text: String) -> String {
    var result = text
    if result.contains("<"), let regex = ContactShareUtilities.shareTokenRegex {
      let nsRange = NSRange(result.startIndex..., in: result)
      let matches = regex.matches(in: result, range: nsRange)
      if !matches.isEmpty {
        var rewritten = ""
        var cursor = result.startIndex
        for match in matches {
          guard let matchRange = Range(match.range, in: result),
                let parsed = ContactShareUtilities.parseShare(String(result[matchRange])) else {
            continue
          }
          rewritten += result[cursor..<matchRange.lowerBound]
          rewritten += parsed.name
          cursor = matchRange.upperBound
        }
        rewritten += result[cursor...]
        result = rewritten
      }
    }

    if result.contains("@["), let regex = MentionUtilities.mentionRegex {
      let nsRange = NSRange(result.startIndex..., in: result)
      result = regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: "@$1")
    }

    return result
  }

  public func matches(
    rawText: String,
    senderName: String? = nil,
    fallbackHexPrefix: String? = nil
  ) -> Bool {
    guard !tokens.isEmpty, !MCOImageCodec.isMCOImageText(rawText) else { return false }
    let parsed = rawText.contains(MeshSeqCodec.textPrefix) ? MeshSeqCodec.parseChatMessage(rawText) : nil
    if parsed?.isPureSequenceMessage == true { return false }
    let searchableRaw = parsed?.proseText ?? rawText
    let normalized = parsed != nil
      ? Self.normalizeInlineTokens(in: searchableRaw)
      : Self.normalizeSearchableText(rawText, parsed: nil)
    let hasSeparateNormalized = normalized != searchableRaw

    return tokens.allSatisfy { token in
      if searchableRaw.localizedStandardContains(token) { return true }
      if hasSeparateNormalized, normalized.localizedStandardContains(token) { return true }
      if let senderName, senderName.localizedStandardContains(token) { return true }
      if let fallbackHexPrefix, fallbackHexPrefix.localizedStandardContains(token) { return true }
      return false
    }
  }

  public static func highlightRanges(
    for tokens: [String],
    in attributed: AttributedString
  ) -> [Range<AttributedString.Index>] {
    guard !tokens.isEmpty else { return [] }
    var rawRanges: [Range<AttributedString.Index>] = []

    for token in tokens where !token.isEmpty {
      var cursor = attributed.startIndex
      while cursor < attributed.endIndex,
            let found = attributed[cursor...].range(
              of: token,
              options: [.caseInsensitive, .diacriticInsensitive],
              locale: .current
            ) {
        rawRanges.append(found)
        guard found.upperBound > cursor else { break }
        cursor = found.upperBound
      }
    }

    guard !rawRanges.isEmpty else { return [] }
    rawRanges.sort { $0.lowerBound < $1.lowerBound }

    var merged: [Range<AttributedString.Index>] = [rawRanges[0]]
    for range in rawRanges.dropFirst() {
      let lastIndex = merged.count - 1
      if range.lowerBound <= merged[lastIndex].upperBound {
        let newUpper = max(merged[lastIndex].upperBound, range.upperBound)
        merged[lastIndex] = merged[lastIndex].lowerBound..<newUpper
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  static func matchesAnyMECPPhrase(tokens: [String]) -> Bool {
    MECPCatalog.containsMatchingPhrase(tokens: tokens)
  }
}
