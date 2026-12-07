import SwiftUI

struct ActionsCopySection: View {
  let onCopy: () -> Void

  var body: some View {
    ActionsGroupedCard {
      ActionButton(
        title: L10n.Chats.Chats.Message.Action.copy,
        icon: "doc.on.doc",
        action: onCopy
      )
    }
  }
}
