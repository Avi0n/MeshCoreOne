import MC1Services
import SwiftUI

private enum SnippetMetrics {
  static let leadingContextCharacters = 24
  static let maxLineLimit = 2
}

struct SearchSnippetText: View {
  let text: String
  let tokens: [String]
  var senderPrefix: String?

  var body: some View {
    Text(attributedSnippet)
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .lineLimit(SnippetMetrics.maxLineLimit)
  }

  private var attributedSnippet: AttributedString {
    let singleLine = text.replacingOccurrences(of: "\n", with: " ")
    let excerpt = Self.excerpt(from: singleLine, tokens: tokens)
    let displayString: String = if let senderPrefix, !senderPrefix.isEmpty {
      "\(senderPrefix): \(excerpt)"
    } else {
      excerpt
    }
    var attributed = AttributedString(displayString)
    let ranges = ChatSearchQuery.highlightRanges(for: tokens, in: attributed)
    for range in ranges {
      attributed[range].font = .subheadline.weight(.semibold)
      attributed[range].foregroundColor = .primary
    }
    return attributed
  }

  private static func excerpt(from text: String, tokens: [String]) -> String {
    guard !tokens.isEmpty else { return text }

    var earliestStart: String.Index?
    for token in tokens where !token.isEmpty {
      if let match = text.range(
        of: token,
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: .current
      ) {
        if earliestStart == nil || match.lowerBound < earliestStart! {
          earliestStart = match.lowerBound
        }
      }
    }

    guard let matchStart = earliestStart else { return text }
    let offset = text.distance(from: text.startIndex, to: matchStart)
    guard offset > SnippetMetrics.leadingContextCharacters else { return text }

    let sliceStart = text.index(matchStart, offsetBy: -SnippetMetrics.leadingContextCharacters)
    return "…" + String(text[sliceStart...])
  }
}
