import SwiftUI

/// Button to scroll to latest message with unread badge
struct ScrollToBottomButton: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let isVisible: Bool
  let unreadCount: Int
  let onTap: () -> Void

  private static let buttonSize: CGFloat = 44
  private static let transitionDuration: Double = 0.2
  private static let hiddenScale: CGFloat = 0.5

  private var visibilityAnimation: Animation? {
    reduceMotion ? nil : .snappy(duration: Self.transitionDuration)
  }

  var body: some View {
    ZStack {
      if isVisible {
        Button(action: onTap) {
          Image(systemName: "chevron.down")
            .font(.body.bold())
            .frame(width: Self.buttonSize, height: Self.buttonSize)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .liquidGlassInteractive(in: .circle)
        .overlay(alignment: .topTrailing) {
          UnreadBadge(count: unreadCount, tint: .blue)
        }
        .accessibilityLabel(L10n.Chats.Chats.ScrollButton.ScrollToBottom.accessibilityLabel)
        .accessibilityValue(unreadCount > 0 ? L10n.Chats.Chats.ScrollButton.ScrollToBottom.accessibilityValue(unreadCount) : "")
        .accessibilityIdentifier(ChatScrollConstants.scrollToBottomButtonIdentifier)
        #if DEBUG
          .background {
            HostedIdentifierView(identifier: ChatScrollConstants.scrollToBottomButtonIdentifier)
          }
        #endif
          .transition(.scale(scale: Self.hiddenScale).combined(with: .opacity))
      }
    }
    .frame(width: Self.buttonSize, height: Self.buttonSize)
    .allowsHitTesting(isVisible)
    .animation(visibilityAnimation, value: isVisible)
  }

  #if DEBUG
    /// Hosted tests walk `UIView.accessibilityIdentifier`. iOS 26 Liquid Glass
    /// does not copy SwiftUI `.accessibilityIdentifier` onto that property.
    private struct HostedIdentifierView: UIViewRepresentable {
      var identifier: String

      func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.accessibilityIdentifier = identifier
        return view
      }

      func updateUIView(_ uiView: UIView, context: Context) {
        uiView.accessibilityIdentifier = identifier
      }
    }
  #endif
}

#Preview("Visible with unread") {
  ScrollToBottomButton(isVisible: true, unreadCount: 5, onTap: {})
    .padding(50)
}

#Preview("Visible no unread") {
  ScrollToBottomButton(isVisible: true, unreadCount: 0, onTap: {})
    .padding(50)
}

#Preview("Hidden") {
  ScrollToBottomButton(isVisible: false, unreadCount: 3, onTap: {})
    .padding(50)
}
