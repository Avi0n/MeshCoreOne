import MC1Services
import SwiftUI

struct ChatSearchResultsSheet: View {
  @Environment(\.dismiss) private var dismiss

  @Bindable var searchState: ChatSearchState

  var body: some View {
    NavigationStack {
      List {
        ForEach(Array(searchState.hits.enumerated()), id: \.element.id) { index, hit in
          Button {
            dismiss()
            searchState.selectHit(at: index)
          } label: {
            hitRow(hit, isSelected: index == searchState.currentHitIndex)
          }
          .buttonStyle(.plain)
        }
      }
      .navigationTitle(L10n.Chats.Chats.Search.resultsTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.Chats.Chats.Common.done) {
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private func hitRow(_ hit: ConversationSearchHit, isSelected: Bool) -> some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          if let senderName = hit.senderName, !senderName.isEmpty {
            Text(senderName)
              .font(.subheadline)
              .fontWeight(.semibold)
              .foregroundStyle(.primary)
              .lineLimit(1)
          }
          Spacer(minLength: 8)
          Text(hit.sortDate, format: .dateTime.month(.abbreviated).day().hour().minute())
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        SearchSnippetText(
          text: hit.displayText,
          tokens: searchState.highlight.tokens
        )
      }

      if isSelected {
        Image(systemName: "checkmark")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tint)
          .padding(.top, 2)
      }
    }
    .contentShape(.rect)
  }
}
