import Foundation
import MC1Services

/// Tiled room item. Chrome flags live here so `ChatTiledView` reconfigures
/// when a cluster follow-up hides the previous avatar (DTO equality would not).
struct RoomTiledRow: Identifiable, Hashable, Sendable {
  let message: RoomMessageDTO
  let showTimestamp: Bool
  let showSenderName: Bool
  let showAvatar: Bool
  let translation: MessageTranslationChrome?
  let meshSeqs: [MeshSeqContent]
  let proseText: String?
  let formattedProse: AttributedString?

  init(
    message: RoomMessageDTO,
    showTimestamp: Bool,
    showSenderName: Bool,
    showAvatar: Bool,
    translation: MessageTranslationChrome?,
    meshSeqs: [MeshSeqContent] = [],
    proseText: String? = nil,
    formattedProse: AttributedString? = nil
  ) {
    self.message = message
    self.showTimestamp = showTimestamp
    self.showSenderName = showSenderName
    self.showAvatar = showAvatar
    self.translation = translation
    self.meshSeqs = meshSeqs
    self.proseText = proseText
    self.formattedProse = formattedProse
  }

  var id: UUID {
    message.id
  }
}
