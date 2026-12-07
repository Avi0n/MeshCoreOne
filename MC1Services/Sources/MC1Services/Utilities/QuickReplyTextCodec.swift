import Foundation

public enum QuickReplyTextCodec {
  public static func formatForEditor(_ segments: [QuickReplySegment]) -> String {
    segments.map { segment in
      switch segment {
      case let .text(text): text
      case let .token(token): token.placeholder
      }
    }.joined()
  }

  public static func parse(
    _ text: String,
    allowedTokens: [QuickReplyToken] = QuickReplyToken.allCases
  ) -> [QuickReplySegment] {
    let allowedSet: Set<QuickReplyToken>? = allowedTokens.count == QuickReplyToken.allCases.count
      ? nil
      : Set(allowedTokens)
    var segments: [QuickReplySegment] = []
    var literalBuffer = ""
    var cursor = text.startIndex

    func flushLiteral() {
      guard !literalBuffer.isEmpty else { return }
      if case let .text(existing)? = segments.last {
        segments[segments.count - 1] = .text(existing + literalBuffer)
      } else {
        segments.append(.text(literalBuffer))
      }
      literalBuffer = ""
    }

    while cursor < text.endIndex {
      if text[cursor] == "{",
         let closing = text[text.index(after: cursor)...].firstIndex(of: "}") {
        let innerStart = text.index(after: cursor)
        let candidate = String(text[innerStart..<closing])
        if let token = matchToken(candidate, allowedSet: allowedSet) {
          flushLiteral()
          segments.append(.token(token))
          cursor = text.index(after: closing)
          continue
        }
      }
      literalBuffer.append(text[cursor])
      cursor = text.index(after: cursor)
    }

    flushLiteral()
    return segments
  }

  private static let tokensByLowercasedName: [String: QuickReplyToken] = Dictionary(
    uniqueKeysWithValues: QuickReplyToken.allCases.map { ($0.rawValue.lowercased(), $0) }
  )

  private static func matchToken(_ raw: String, allowedSet: Set<QuickReplyToken>?) -> QuickReplyToken? {
    guard let token = tokensByLowercasedName[raw.lowercased()] else { return nil }
    if let allowedSet, !allowedSet.contains(token) {
      return nil
    }
    return token
  }
}
