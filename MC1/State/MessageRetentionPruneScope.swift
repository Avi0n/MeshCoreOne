import Foundation
import MC1Services

/// Affected conversation identifiers published alongside `AppState.messagesPrunedVersion`
/// without retaining per-message UUID sets on process-lifetime state.
struct MessageRetentionPruneScope: Sendable, Equatable {
  let affectedConversationIDs: Set<ChatConversationID>
  let affectedRoomSessionIDs: Set<UUID>

  init(result: MessageRetentionPruneResult) {
    affectedConversationIDs = result.affectedConversationIDs
    affectedRoomSessionIDs = result.affectedRoomSessionIDs
  }
}
