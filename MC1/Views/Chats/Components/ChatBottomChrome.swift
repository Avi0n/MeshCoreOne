import SwiftUI

struct ChatBottomChrome<Content: View>: View {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  let canvas: Color
  var homeInset: CGFloat
  @ViewBuilder var content: () -> Content

  private var usesOpaqueChrome: Bool {
    ChatBottomChrome<EmptyView>.usesOpaqueChrome(
      reduceTransparency: reduceTransparency,
      contrast: colorSchemeContrast
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      content()
        .chatKeyboardLiftPadding()
      ChatWindowBottomInset(height: homeInset)
    }
    .background {
      if usesOpaqueChrome {
        canvas.ignoresSafeArea(.container, edges: .bottom)
      }
    }
    .chatComposeBarFade(canvas: canvas)
  }
}

extension ChatBottomChrome where Content == EmptyView {
  static func usesOpaqueChrome(
    reduceTransparency: Bool,
    contrast: ColorSchemeContrast
  ) -> Bool {
    if #available(iOS 26.0, *) {
      return reduceTransparency || contrast == .increased
    }
    return true
  }
}
