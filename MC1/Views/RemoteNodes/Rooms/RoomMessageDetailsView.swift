import MC1Services
import SwiftUI

struct RoomMessageDetailsView: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 12
    static let headerSpacing: CGFloat = 6
    static let headerLeading: CGFloat = 4
  }

  let message: RoomMessageDTO
  let summary: MessageDetailsSummary

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Metrics.headerSpacing) {
        Text(L10n.Chats.Chats.Message.Action.details)
          .font(.caption.weight(.semibold))
          .textCase(.uppercase)
          .foregroundStyle(.secondary)
          .padding(.leading, Metrics.headerLeading)

        ActionsMetadataCard(items: MessageMetadataItem.items(for: message))
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.vertical, Metrics.verticalPadding)
    }
    .navigationTitle(summary.title)
    .navigationBarTitleDisplayMode(.inline)
  }
}
