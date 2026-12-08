import SwiftUI

struct MaidenheadGridSquareRow: View {
  let title: String
  let square: String

  var body: some View {
    LabeledContent(title) {
      Text(square)
        .font(.body.monospaced())
        .textSelection(.enabled)
        .accessibilityLabel(Text(Self.spelledOutAccessibilityString(for: square)))
    }
  }

  static func spelledOutAccessibilityString(for square: String) -> AttributedString {
    var attributed = AttributedString(square)
    attributed.accessibilitySpeechSpellsOutCharacters = true
    return attributed
  }
}
