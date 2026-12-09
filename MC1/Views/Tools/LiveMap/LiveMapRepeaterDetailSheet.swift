import MC1Services
import SwiftUI

/// Repeater detail sheet shared by the docked/map-only workspace and the stacked panel presenter.
struct LiveMapRepeaterDetailSheet: View {
  @Environment(\.appState) private var appState

  let selection: MapCalloutSelection
  let viewModel: LiveMapViewModel

  @State private var addingDiscoveredNodeID: UUID?
  @State private var errorMessage: String?

  var body: some View {
    Group {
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
    .presentationDetents([.medium, .large])
    .errorAlert($errorMessage)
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
