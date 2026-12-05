import SwiftUI

/// Glass filter bar for the Chats tab.
struct ChatFilterPicker: View {
  @Binding var selection: ChatFilter
  let isSearching: Bool

  private var effectiveSelection: Binding<ChatFilter> {
    Binding(
      get: {
        if isSearching, selection == .unread {
          return .all
        }
        return selection
      },
      set: { selection = $0 }
    )
  }

  var body: some View {
    GlassFilterBar(
      selection: effectiveSelection,
      isSearching: false,
      pickerLabel: L10n.Chats.Chats.Filter.title,
      title: { $0.localizedName },
      filters: isSearching ? ChatFilter.searchScopes : nil
    )
  }
}
