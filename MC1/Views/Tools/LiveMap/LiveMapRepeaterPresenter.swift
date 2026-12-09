import SwiftUI

/// Presents the tapped repeater's detail sheet above the Live Map bottom sheet so
/// presenting from the workspace does not dismiss the panel sheet underneath.
struct LiveMapRepeaterPresenter<Content: View>: View {
  let viewModel: LiveMapViewModel
  let isActiveHost: Bool
  @ViewBuilder let content: () -> Content

  var body: some View {
    content()
      .sheet(item: selection) { selection in
        LiveMapRepeaterDetailSheet(selection: selection, viewModel: viewModel)
      }
  }

  private var selection: Binding<MapCalloutSelection?> {
    Binding(
      get: { isActiveHost ? viewModel.selectedRepeater : nil },
      set: { newValue in
        guard isActiveHost else { return }
        viewModel.selectedRepeaterID = newValue?.id
      }
    )
  }
}
