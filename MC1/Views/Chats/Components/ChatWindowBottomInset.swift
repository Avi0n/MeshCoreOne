import SwiftUI
import UIKit

/// Reserves the resting bottom clearance the chat chrome supplies.
/// The chrome chooses the height. A descendant inset can include the tab bar while it hides.
struct ChatWindowBottomInset: View {
  private let heightOverride: CGFloat?
  @Environment(\.chatWindowHomeInset) private var homeInset

  init() {
    heightOverride = nil
  }

  init(height: CGFloat) {
    heightOverride = height
  }

  private var height: CGFloat {
    heightOverride ?? homeInset
  }

  var body: some View {
    if height > 0 {
      Representable(height: height)
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  private struct Representable: UIViewRepresentable {
    var height: CGFloat

    func makeUIView(context: Context) -> ChatWindowBottomInsetHost {
      let host = ChatWindowBottomInsetHost()
      host.isUserInteractionEnabled = false
      host.accessibilityElementsHidden = true
      host.reservedHeight = height
      return host
    }

    func updateUIView(_ uiView: ChatWindowBottomInsetHost, context: Context) {
      uiView.reservedHeight = height
    }
  }
}

extension EnvironmentValues {
  @Entry var chatWindowHomeInset: CGFloat = 0
}
