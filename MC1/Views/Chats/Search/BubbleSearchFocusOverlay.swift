import SwiftUI

private enum FocusOverlayMetrics {
  static let strokeWidth: CGFloat = 2
  static let pulseDurationSeconds: Double = 0.55
  static let peakOpacity = 1.0
  static let settledOpacity = 0.75
}

struct BubbleSearchFocusOverlay: View {
  let messageID: UUID
  let cornerRadius: CGFloat

  @Environment(\.chatSearchHighlight) private var highlight
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var ringOpacity = 0.0

  private var isFocused: Bool {
    guard let highlight, highlight.matchingIDs.contains(messageID) else { return false }
    return highlight.focusedMessageID == messageID
  }

  private var pulseToken: Int {
    guard let highlight, highlight.matchingIDs.contains(messageID) else { return 0 }
    return highlight.focusPulseToken
  }

  var body: some View {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      .strokeBorder(Color.yellow, lineWidth: FocusOverlayMetrics.strokeWidth)
      .opacity(isFocused ? ringOpacity : 0)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .onAppear {
        if isFocused {
          ringOpacity = FocusOverlayMetrics.settledOpacity
        }
      }
      .onChange(of: isFocused) { _, focused in
        ringOpacity = focused ? FocusOverlayMetrics.settledOpacity : 0
      }
      .onChange(of: pulseToken) { _, _ in
        guard isFocused else { return }
        if reduceMotion {
          ringOpacity = FocusOverlayMetrics.settledOpacity
        } else {
          ringOpacity = FocusOverlayMetrics.peakOpacity
          withAnimation(.easeOut(duration: FocusOverlayMetrics.pulseDurationSeconds)) {
            ringOpacity = FocusOverlayMetrics.settledOpacity
          }
        }
      }
  }
}
