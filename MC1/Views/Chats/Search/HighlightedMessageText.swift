import MC1Services
import SwiftUI

private enum HighlightMetrics {
  static let incomingSecondaryOpacity = 0.30
  static let incomingSecondaryHighContrastOpacity = 0.50
  static let outgoingSecondaryOpacity = 0.28
  static let outgoingSecondaryHighContrastOpacity = 0.42
}

struct HighlightedMessageText: View {
  let messageID: UUID
  let attributed: AttributedString?
  let plainText: String?
  let rawFallback: String
  let baseColor: Color
  let isOutgoing: Bool

  @Environment(\.chatSearchHighlight) private var highlight
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  var body: some View {
    baseText
      .font(.body)
      .foregroundStyle(baseColor)
  }

  private var baseText: Text {
    guard let highlight,
          !highlight.tokens.isEmpty,
          highlight.matchingIDs.contains(messageID) else {
      if let plainText {
        return Text(plainText)
      }
      return Text(attributed ?? AttributedString(rawFallback))
    }

    var result = plainText.map { AttributedString($0) } ?? attributed ?? AttributedString(rawFallback)
    let ranges = ChatSearchQuery.highlightRanges(for: highlight.tokens, in: result)
    guard !ranges.isEmpty else {
      return Text(result)
    }

    let isFocused = highlight.focusedMessageID == messageID
    let highContrast = colorSchemeContrast == .increased
    let backgroundColor: Color
    let foregroundColor: Color

    if isFocused {
      backgroundColor = .yellow
      foregroundColor = .black
    } else if isOutgoing {
      let opacity = highContrast
        ? HighlightMetrics.outgoingSecondaryHighContrastOpacity
        : HighlightMetrics.outgoingSecondaryOpacity
      backgroundColor = Color.white.opacity(opacity)
      foregroundColor = baseColor
    } else {
      let opacity = highContrast
        ? HighlightMetrics.incomingSecondaryHighContrastOpacity
        : HighlightMetrics.incomingSecondaryOpacity
      backgroundColor = Color.yellow.opacity(opacity)
      foregroundColor = baseColor
    }

    for range in ranges {
      result[range].backgroundColor = backgroundColor
      result[range].foregroundColor = foregroundColor
    }
    return Text(result)
  }
}
