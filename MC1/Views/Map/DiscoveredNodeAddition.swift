import MC1Services

/// Adds a discovered node to the connected radio's contacts.
@MainActor
enum DiscoveredNodeAddition {
  /// Returns the message to show when the add fails, or nil once it succeeds.
  static func add(_ node: DiscoveredNodeDTO, appState: AppState) async -> String? {
    guard let contactService = appState.services?.contactService else {
      return L10n.Contacts.Contacts.Add.Error.notConnected
    }
    do {
      try await contactService.addOrUpdateContact(
        radioID: node.radioID,
        contact: node.makeContactFrame()
      )
      return nil
    } catch ContactServiceError.contactTableFull {
      if let maxContacts = appState.connectedDevice?.maxContacts {
        return L10n.Contacts.Contacts.Add.Error.nodeListFull(Int(maxContacts))
      }
      return L10n.Contacts.Contacts.Add.Error.nodeListFullSimple
    } catch {
      return error.userFacingMessage
    }
  }
}
