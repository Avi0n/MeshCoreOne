import MC1Services
import SwiftUI

/// Long-press info and actions sheet for a room server message. Mirrors the
/// chat `MessageActionsSheet` layout but carries no reactions and only the
/// metadata a server-pushed room message actually has.
struct RoomMessageActionsSheet: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let topPadding: CGFloat = 20
    static let bottomPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 10
  }

  let message: RoomMessageDTO
  let availability: RoomMessageActionAvailability
  let onAction: (RoomMessageAction) -> Void

  @Environment(\.dismiss) private var dismiss
  @AppStorage(AppStorageKey.replyWithQuote.rawValue) private var replyWithQuote = AppStorageKey.defaultReplyWithQuote
  @State private var isShowingDetails = false

  private var detailsSummary: MessageDetailsSummary {
    MessageDetailsSummary.make(roomMessage: message)
  }

  private var primaryTiles: [ActionsPrimaryTilesRow.Tile] {
    var tiles: [ActionsPrimaryTilesRow.Tile] = []
    if availability.canReply {
      tiles.append(ActionsPrimaryTilesRow.Tile(
        id: "reply",
        title: replyWithQuote ? L10n.Chats.Chats.Message.Action.reply : L10n.Chats.Chats.Message.Action.mention,
        systemImage: "arrowshape.turn.up.left",
        action: { performAction(.reply) }
      ))
    }
    if availability.canSendDM {
      tiles.append(ActionsPrimaryTilesRow.Tile(
        id: "sendDM",
        title: L10n.Chats.Chats.Message.Action.sendDM,
        systemImage: "bubble.left.and.bubble.right",
        action: { performAction(.sendDM) }
      ))
    }
    if availability.canSendAgain {
      tiles.append(ActionsPrimaryTilesRow.Tile(
        id: "sendAgain",
        title: L10n.Chats.Chats.Message.Action.sendAgain,
        systemImage: "arrow.uturn.forward",
        action: { performAction(.sendAgain) }
      ))
    }
    if !(MeshSeqCodec.parsedSequenceMessage(from: message.text)?.isPureSequenceMessage ?? false) {
      tiles.append(ActionsPrimaryTilesRow.Tile(
        id: "translate",
        title: L10n.Chats.Chats.Message.Action.translate,
        systemImage: "translate",
        action: { performAction(.translate) }
      ))
    }
    return tiles
  }

  var body: some View {
    ActionsSheetContainer(isShowingDetails: $isShowingDetails) {
      rootContent
    } detail: {
      RoomMessageDetailsView(message: message, summary: detailsSummary)
    }
  }

  private var rootContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
        ActionsPrimaryTilesRow(tiles: primaryTiles)

        ActionsCopySection(onCopy: { performAction(.copy) })

        ActionsDetailsSummaryCard(
          summary: detailsSummary,
          onTap: { isShowingDetails = true }
        )
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.top, Metrics.topPadding)
      .padding(.bottom, Metrics.bottomPadding)
    }
  }

  private func performAction(_ action: RoomMessageAction) {
    onAction(action)
    dismiss()
  }
}

#Preview("Incoming") {
  let message = RoomMessageDTO(
    sessionID: UUID(),
    authorKeyPrefix: Data(repeating: 0x55, count: 4),
    authorName: "Alice",
    text: "Anyone near the north trailhead? Roads are washed out past the bridge.",
    timestamp: UInt32(Date().timeIntervalSince1970)
  )
  let session = RemoteNodeSessionDTO(
    radioID: UUID(),
    publicKey: Data(repeating: 0x42, count: 32),
    name: "Test Room",
    role: .roomServer,
    isConnected: true,
    permissionLevel: .readWrite
  )
  return Color.clear.sheet(isPresented: .constant(true)) {
    RoomMessageActionsSheet(
      message: message,
      availability: RoomMessageActionAvailability(message: message, session: session),
      onAction: { _ in }
    )
  }
}

#Preview("Outgoing") {
  let message = RoomMessageDTO(
    sessionID: UUID(),
    authorKeyPrefix: Data(repeating: 0x42, count: 4),
    authorName: "Me",
    text: "Copy that, heading your way.",
    timestamp: UInt32(Date().timeIntervalSince1970),
    isFromSelf: true,
    status: .delivered,
    roundTripTime: 842
  )
  let session = RemoteNodeSessionDTO(
    radioID: UUID(),
    publicKey: Data(repeating: 0x42, count: 32),
    name: "Test Room",
    role: .roomServer,
    isConnected: true,
    permissionLevel: .readWrite
  )
  return Color.clear.sheet(isPresented: .constant(true)) {
    RoomMessageActionsSheet(
      message: message,
      availability: RoomMessageActionAvailability(message: message, session: session),
      onAction: { _ in }
    )
  }
}
