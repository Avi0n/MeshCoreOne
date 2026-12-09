import Foundation

public extension MeshSeqCodec {
  private static let trailingPunctuationScalars: Set<UInt32> = [
    0x002E, // .
    0x002C, // ,
    0x0029, // )
    0x0021, // !
    0x003F, // ?
    0x003A, // :
    0x0022 // "
  ]

  static func findSequences(in text: String) -> [MeshSeqTokenMatch] {
    guard text.contains(textPrefix) else { return [] }
    let scalars = text.unicodeScalars
    var matches: [MeshSeqTokenMatch] = []
    var cursor = scalars.startIndex

    while cursor < scalars.endIndex {
      while cursor < scalars.endIndex,
            MeshSeqTextCleaner.tokenWhitespaceScalars.contains(scalars[cursor].value) {
        scalars.formIndex(after: &cursor)
      }
      guard cursor < scalars.endIndex else { break }
      let tokenStart = cursor
      while cursor < scalars.endIndex,
            !MeshSeqTextCleaner.tokenWhitespaceScalars.contains(scalars[cursor].value) {
        scalars.formIndex(after: &cursor)
      }
      let tokenEnd = cursor

      var seqStart = tokenStart
      while seqStart < tokenEnd,
            MeshSeqTextCleaner.invisibleDroppedScalars.contains(scalars[seqStart].value) {
        scalars.formIndex(after: &seqStart)
      }
      guard text[seqStart..<tokenEnd].hasPrefix(textPrefix) else { continue }
      let bodyStart = scalars.index(seqStart, offsetBy: textPrefix.count)
      guard bodyStart < tokenEnd else { continue }

      if let match = decodeChatToken(
        text: text,
        range: seqStart..<tokenEnd,
        bodyRange: bodyStart..<tokenEnd
      ) {
        matches.append(match)
        continue
      }

      var visibleEnd = tokenEnd
      while visibleEnd > bodyStart {
        let prev = scalars.index(before: visibleEnd)
        if MeshSeqTextCleaner.invisibleDroppedScalars.contains(scalars[prev].value) {
          visibleEnd = prev
        } else {
          break
        }
      }
      guard visibleEnd > bodyStart else { continue }
      let retryEnd = scalars.index(before: visibleEnd)
      guard retryEnd > bodyStart,
            trailingPunctuationScalars.contains(scalars[retryEnd].value) else {
        continue
      }
      if let match = decodeChatToken(
        text: text,
        range: seqStart..<retryEnd,
        bodyRange: bodyStart..<retryEnd
      ) {
        matches.append(match)
      }
    }

    return matches
  }

  static func parseChatMessage(_ text: String) -> MeshSeqChatMessageParse? {
    let matches = findSequences(in: text)
    guard !matches.isEmpty else { return nil }
    let prose = buildProseText(from: text, matches: matches)
    return MeshSeqChatMessageParse(matches: matches, proseText: prose)
  }

  static func parsedSequenceMessage(from text: String) -> ParsedMeshSeqMessage? {
    parseChatMessage(text)?.makeParsedMessage()
  }

  static func proseExcludingSequences(from text: String) -> String {
    guard text.contains(textPrefix) else { return text }
    return parseChatMessage(text)?.proseText ?? text
  }

  static func displaySummaryText(
    for text: String,
    parsed: MeshSeqChatMessageParse? = nil,
    fallbackTitle: String
  ) -> String {
    guard let resolved = parsed ?? parseChatMessage(text) else { return text }
    if resolved.isPureSequenceMessage, resolved.matches.count == 1 {
      if let title = trimmedTitle(for: resolved.matches[0]) {
        return "♪ \(title)"
      }
      return fallbackTitle
    }
    var output = ""
    var cursor = text.startIndex
    for match in resolved.matches {
      output.append(contentsOf: text[cursor..<match.range.lowerBound])
      if let title = trimmedTitle(for: match) {
        output.append("♪ \(title)")
      } else if !fallbackTitle.isEmpty {
        output.append(fallbackTitle == "♪" ? "♪" : "♪ \(fallbackTitle)")
      } else {
        output.append("♪")
      }
      cursor = match.range.upperBound
    }
    output.append(contentsOf: text[cursor..<text.endIndex])
    return String(trimDroppedEdges(output))
  }

  private static func trimmedTitle(for match: MeshSeqTokenMatch) -> String? {
    if let raw = match.song.message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      return raw
    }
    return nil
  }

  private static func decodeChatToken(
    text: String,
    range: Range<String.Index>,
    bodyRange: Range<String.Index>
  ) -> MeshSeqTokenMatch? {
    let cleaned = MeshSeqTextCleaner.cleanText(String(text[bodyRange]))
    guard !cleaned.isEmpty,
          cleaned.utf8.count <= maximumInspectableBodyChars,
          Base91.isEncodedText(cleaned[...]),
          let raw = try? Base91.decode(cleaned),
          !raw.isEmpty,
          Base91.encode(raw) == cleaned,
          let song = try? MeshSeqV4Decoder.decode(
            payload: raw,
            maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
          ) else {
      return nil
    }
    return MeshSeqTokenMatch(
      range: range,
      canonicalText: textPrefix + cleaned,
      rawPayload: raw,
      song: song
    )
  }

  private static func buildProseText(from text: String, matches: [MeshSeqTokenMatch]) -> String {
    var rawProse = ""
    var cursor = text.startIndex
    for match in matches {
      rawProse.append(contentsOf: text[cursor..<match.range.lowerBound])
      cursor = match.range.upperBound
    }
    rawProse.append(contentsOf: text[cursor..<text.endIndex])

    var normalized = String.UnicodeScalarView()
    var lastWasHorizontalSpace = false
    for scalar in trimDroppedEdges(rawProse).unicodeScalars {
      let value = scalar.value
      if MeshSeqTextCleaner.invisibleDroppedScalars.contains(value) {
        continue
      }
      let isHorizontalSpace = MeshSeqTextCleaner.tokenWhitespaceScalars.contains(value) && value != 0x000A && value != 0x000D
      if isHorizontalSpace {
        if !lastWasHorizontalSpace {
          normalized.append(scalar)
          lastWasHorizontalSpace = true
        }
      } else {
        normalized.append(scalar)
        lastWasHorizontalSpace = false
      }
    }

    let collapsed = String(trimDroppedEdges(String(normalized)))
    if matches.count == 1,
       collapsed.unicodeScalars.count == 1,
       let soleScalar = collapsed.unicodeScalars.first,
       trailingPunctuationScalars.contains(soleScalar.value) {
      let matchEnd = matches[0].range.upperBound
      let remaining = text[matchEnd..<text.endIndex]
      if remaining.unicodeScalars.first == soleScalar {
        let afterPunctuation = text.unicodeScalars.index(after: matchEnd)
        if text[afterPunctuation..<text.endIndex].unicodeScalars.allSatisfy({
          MeshSeqTextCleaner.droppedTextScalars.contains($0.value)
        }) {
          return ""
        }
      }
    }
    return collapsed
  }
}
