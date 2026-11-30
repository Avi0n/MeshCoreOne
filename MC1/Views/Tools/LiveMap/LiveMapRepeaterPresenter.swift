import MC1Services
import SwiftUI

/// Presents the tapped repeater's detail sheet from the Live Map panel: on iPhone the map
/// sits under the panel sheet, and presenting from the map would dismiss that sheet.
struct LiveMapRepeaterPresenter<Content: View>: View {
  @Environment(\.appState) private var appState

  let viewModel: LiveMapViewModel
  @ViewBuilder let content: () -> Content

  @State private var addingDiscoveredNodeID: UUID?
  @State private var errorMessage: String?

  var body: some View {
    content()
      .sheet(item: selection) { selection in
        detailSheet(for: selection)
          .presentationDetents([.medium, .large])
      }
      .errorAlert($errorMessage)
  }

  private var selection: Binding<MapCalloutSelection?> {
    Binding(
      get: { viewModel.selectedRepeater },
      set: { viewModel.selectedRepeaterID = $0?.id }
    )
  }

  @ViewBuilder
  private func detailSheet(for selection: MapCalloutSelection) -> some View {
    switch selection {
    case let .contact(contact):
      ContactDetailSheet(
        contact: contact,
        onMessage: { appState.navigation.navigateToChat(with: contact) },
        onDelete: { viewModel.selectedRepeaterID = nil }
      )
    case let .discovered(node):
      DiscoveredNodeDetailSheet(
        node: node,
        isAdding: addingDiscoveredNodeID == node.id,
        onAdd: { add(node) }
      )
    }
  }

  /// Closes the sheet once the node is a contact, as the Map tab does.
  private func add(_ node: DiscoveredNodeDTO) {
    guard addingDiscoveredNodeID == nil else { return }
    addingDiscoveredNodeID = node.id
    Task {
      defer { addingDiscoveredNodeID = nil }
      if let message = await DiscoveredNodeAddition.add(node, appState: appState) {
        errorMessage = message
        return
      }
      if viewModel.selectedRepeaterID == node.id {
        viewModel.selectedRepeaterID = nil
      }
    }
  }
}
