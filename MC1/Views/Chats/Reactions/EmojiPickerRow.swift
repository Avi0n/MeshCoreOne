import SwiftUI

/// Horizontal row of emoji buttons for quick reaction selection.
/// Uses `ViewThatFits` to center when content fits, scrolling when it overflows.
struct EmojiPickerRow: View {
  let emojis: [String]
  let onSelect: (String) -> Void
  let onOpenKeyboard: () -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      EmojiButtonRow(emojis: emojis, onSelect: onSelect, onOpenKeyboard: onOpenKeyboard)
        .padding(.horizontal)

      ScrollView(.horizontal) {
        EmojiButtonRow(emojis: emojis, onSelect: onSelect, onOpenKeyboard: onOpenKeyboard)
          .padding(.horizontal)
      }
      .scrollIndicators(.hidden)
    }
    .frame(maxWidth: .infinity)
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
  }
}

private struct EmojiButtonRow: View {
  private enum Metrics {
    static let spacing: CGFloat = 8
    static let buttonSize: CGFloat = 44
    static let highContrastBorderWidth: CGFloat = 1
  }

  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  let emojis: [String]
  let onSelect: (String) -> Void
  let onOpenKeyboard: () -> Void

  var body: some View {
    HStack(spacing: Metrics.spacing) {
      ForEach(emojis, id: \.self) { emoji in
        Button {
          onSelect(emoji)
        } label: {
          Text(emoji)
            .font(.title)
            .frame(width: Metrics.buttonSize, height: Metrics.buttonSize)
            .background(Color(.secondarySystemGroupedBackground), in: .circle)
            .overlay {
              if colorSchemeContrast == .increased {
                Circle().strokeBorder(Color(.separator), lineWidth: Metrics.highContrastBorderWidth)
              }
            }
        }
        .buttonStyle(ActionsPressHighlightButtonStyle(shape: Circle()))
        .accessibilityLabel(emoji.emojiAccessibilityName)
      }

      Button(action: onOpenKeyboard) {
        Image(systemName: "plus")
          .font(.title2)
          .foregroundStyle(.secondary)
          .frame(width: Metrics.buttonSize, height: Metrics.buttonSize)
          .background(Color(.secondarySystemFill), in: .circle)
          .overlay {
            if colorSchemeContrast == .increased {
              Circle().strokeBorder(Color(.separator), lineWidth: Metrics.highContrastBorderWidth)
            }
          }
      }
      .buttonStyle(ActionsPressHighlightButtonStyle(shape: Circle()))
      .accessibilityLabel(L10n.Chats.Reactions.moreEmojis)
    }
  }
}

#Preview {
  EmojiPickerRow(
    emojis: ["👍", "👎", "❤️", "😂", "😮", "😢"],
    onSelect: { _ in },
    onOpenKeyboard: {}
  )
  .padding()
  .background(Color(.systemGroupedBackground))
}
