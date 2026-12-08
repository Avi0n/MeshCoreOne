import Foundation
import MC1Services

enum MeshSeqPlaybackScope: Hashable, Sendable {
  case chat(ChatConversationID)
  case room(UUID)
}
