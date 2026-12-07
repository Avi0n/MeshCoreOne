import SwiftUI

struct ActionsPressHighlightButtonStyle<HighlightShape: Shape>: ButtonStyle {
  let shape: HighlightShape

  init(shape: HighlightShape) {
    self.shape = shape
  }

  init() where HighlightShape == Rectangle {
    shape = Rectangle()
  }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .overlay {
        if configuration.isPressed {
          shape.fill(Color(.tertiarySystemFill))
        }
      }
      .contentShape(shape)
  }
}
