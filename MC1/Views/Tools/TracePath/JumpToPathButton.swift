import SwiftUI

struct JumpToPathButton: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let isVisible: Bool
  let onTap: () -> Void

  private static let transitionDuration: Double = 0.2
  private static let hiddenScale: CGFloat = 0.8

  private var visibilityAnimation: Animation? {
    reduceMotion ? nil : .snappy(duration: Self.transitionDuration)
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      if isVisible {
        Button(action: onTap) {
          Label(L10n.Contacts.Contacts.Trace.runBelow, systemImage: "arrow.down")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.accentColor, in: .capsule)
            .liquidGlass(in: .capsule)
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Contacts.Contacts.Trace.jumpLabel)
        .accessibilityHint(L10n.Contacts.Contacts.Trace.jumpHint)
        .transition(.scale(scale: Self.hiddenScale).combined(with: .opacity))
      }
    }
    .allowsHitTesting(isVisible)
    .animation(visibilityAnimation, value: isVisible)
  }
}
