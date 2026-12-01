import SwiftUI

/// Hides the tab bar for a measured sheet layout, and leaves visibility
/// unset so MapToolboxPlacement can hide it when a vertical bar is present.
struct SheetTabBarHider: ViewModifier {
  var hides: Bool

  func body(content: Content) -> some View {
    if hides {
      content.toolbarVisibility(.hidden, for: .tabBar)
    } else {
      content
    }
  }
}
