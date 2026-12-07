import SwiftUI

struct ActionsSheetContainer<RootContent: View, DetailContent: View>: View {
  @Binding var isShowingDetails: Bool
  @ViewBuilder let root: () -> RootContent
  @ViewBuilder let detail: () -> DetailContent

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  @State private var preferredDetent: PresentationDetent = .medium

  private var forcesLargeDetent: Bool {
    horizontalSizeClass == .regular || dynamicTypeSize.isAccessibilitySize
  }

  private var usesOpaqueGroupedCanvas: Bool {
    if #available(iOS 26, *) {
      forcesLargeDetent || preferredDetent == .large || reduceTransparency || colorSchemeContrast == .increased
    } else {
      true
    }
  }

  private var availableDetents: Set<PresentationDetent> {
    forcesLargeDetent ? [.large] : [.medium, .large]
  }

  private var detentSelection: Binding<PresentationDetent> {
    Binding(
      get: { forcesLargeDetent ? .large : preferredDetent },
      set: { newValue in
        if !forcesLargeDetent {
          preferredDetent = newValue
        }
      }
    )
  }

  private var canvasBackground: some View {
    Color(.systemGroupedBackground)
      .opacity(usesOpaqueGroupedCanvas ? 1 : 0)
      .ignoresSafeArea()
  }

  var body: some View {
    NavigationStack {
      root()
        .background { canvasBackground }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $isShowingDetails) {
          detail()
            .background { canvasBackground }
            .toolbarVisibility(.visible, for: .navigationBar)
        }
    }
    .presentationDetents(availableDetents, selection: detentSelection)
    .presentationDragIndicator(.visible)
    .actionsSheetGroupedFallbackBackground()
  }
}

private extension View {
  @ViewBuilder
  func actionsSheetGroupedFallbackBackground() -> some View {
    if #available(iOS 26, *) {
      self
    } else {
      presentationBackground(Color(.systemGroupedBackground))
    }
  }
}
