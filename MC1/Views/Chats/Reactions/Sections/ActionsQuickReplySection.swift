import SwiftUI

private enum QuickReplyMetrics {
  static let capsuleHeight: CGFloat = 34
  static let capsuleHorizontalPadding: CGFloat = 13
  static let capsuleVerticalPadding: CGFloat = 6
  static let capsuleMaxWidth: CGFloat = 260
  static let railSpacing: CGFloat = 7
  static let horizontalMargin: CGFloat = 16
  static let verticalPadding: CGFloat = 9
  static let arrivalNoteSpacing: CGFloat = 6
}

struct ActionsQuickReplySection: View {
  struct Item: Identifiable, Equatable {
    let id: UUID
    let text: String
  }

  let items: [Item]
  let selectedArrivalIndex: Int?
  let onSelect: (String) -> Void
  let onCustomize: () -> Void

  var body: some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: QuickReplyMetrics.arrivalNoteSpacing) {
        if let selectedArrivalIndex {
          Text(L10n.Chats.Chats.QuickReply.usingArrival(selectedArrivalIndex + 1))
            .font(.caption2)
            .fontWeight(.medium)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, QuickReplyMetrics.horizontalMargin)
        }

        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: QuickReplyMetrics.railSpacing) {
            ForEach(items) { item in
              Button {
                onSelect(item.text)
              } label: {
                Text(item.text)
                  .font(.subheadline.weight(.medium))
                  .lineLimit(1)
                  .truncationMode(.tail)
                  .frame(maxWidth: QuickReplyMetrics.capsuleMaxWidth, alignment: .leading)
                  .padding(.horizontal, QuickReplyMetrics.capsuleHorizontalPadding)
                  .padding(.vertical, QuickReplyMetrics.capsuleVerticalPadding)
                  .frame(minHeight: QuickReplyMetrics.capsuleHeight)
                  .background(Color(.secondarySystemFill), in: Capsule())
              }
              .buttonStyle(.plain)
              .foregroundStyle(.primary)
              .accessibilityLabel(L10n.Chats.Chats.QuickReply.pillAccessibilityLabel(item.text))
              .accessibilityHint(L10n.Chats.Chats.QuickReply.pillAccessibilityHint)
            }

            Button(action: onCustomize) {
              Image(systemName: "slider.horizontal.3")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: QuickReplyMetrics.capsuleHeight, height: QuickReplyMetrics.capsuleHeight)
                .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.Chats.Chats.QuickReply.customizeAccessibilityLabel)
            .accessibilityHint(L10n.Chats.Chats.QuickReply.customizeAccessibilityHint)
          }
          .padding(.horizontal, QuickReplyMetrics.horizontalMargin)
        }
      }
      .padding(.vertical, QuickReplyMetrics.verticalPadding)
    }
  }
}
