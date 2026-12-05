import Foundation

/// Store operations for remote node sessions and room messages.
public protocol RoomPersisting: Actor {
  // MARK: - Room Session State

  /// Fetch a remote node session by ID
  func fetchRemoteNodeSession(id: UUID) async throws -> RemoteNodeSessionDTO?

  /// Fetch a remote node session by 32-byte public key
  func fetchRemoteNodeSession(publicKey: Data) async throws -> RemoteNodeSessionDTO?

  /// Fetch a remote node session by 6-byte public key prefix
  func fetchRemoteNodeSessionByPrefix(_ prefix: Data) async throws -> RemoteNodeSessionDTO?

  func fetchRemoteNodeSession(radioID: UUID, publicKeyPrefix prefix: Data) async throws -> RemoteNodeSessionDTO?

  /// Fetch all remote node sessions for a device
  func fetchRemoteNodeSessions(radioID: UUID) async throws -> [RemoteNodeSessionDTO]

  func disconnectAllRemoteNodeSessions(radioID: UUID) async throws

  /// Fetch all connected sessions for re-authentication after BLE reconnection
  func fetchConnectedRemoteNodeSessions() async throws -> [RemoteNodeSessionDTO]

  /// Save or update a remote node session. Backup import uses this full upsert.
  func saveRemoteNodeSessionDTO(_ dto: RemoteNodeSessionDTO) async throws

  /// Applies contact presentation and the login reset (`isConnected = false`) to the current session for this radio and key.
  /// Other stored fields stay. Inserts one row when none exists and drops same-radio duplicates.
  func reuseOrCreateRemoteNodeSession(_ presentation: RoomSessionPresentation) async throws -> RemoteNodeSessionDTO

  /// Update session connection state
  func updateRemoteNodeSessionConnection(id: UUID, isConnected: Bool, permissionLevel: RoomPermissionLevel) async throws

  /// Deletes extra sessions that share `publicKey` with `keepID` on `keepID`'s radio.
  /// Another radio's session for the same node is a separate partition.
  func cleanupDuplicateRemoteNodeSessions(publicKey: Data, keepID: UUID) async throws

  /// Delete remote node session and all associated room messages
  func deleteRemoteNodeSession(id: UUID) async throws

  /// Mark a session as disconnected without changing permission level.
  /// Use for transient disconnections (BLE drop, keep-alive failure, re-auth failure).
  func markSessionDisconnected(_ sessionID: UUID) async throws

  /// Mark a room session as connected. Returns true if the state actually changed.
  @discardableResult
  func markRoomSessionConnected(_ sessionID: UUID) async throws -> Bool

  /// Update room activity timestamps (sort date and optional sync bookmark).
  func updateRoomActivity(_ sessionID: UUID, syncTimestamp: UInt32?) async throws

  // MARK: - Room Message Operations

  func hasRecentlyBlockedMessages(radioID: UUID, conversationID: UUID) async throws -> Bool

  /// Save a new room message
  func saveRoomMessage(_ dto: RoomMessageDTO) async throws

  /// Fetch a room message by ID
  func fetchRoomMessage(id: UUID) async throws -> RoomMessageDTO?

  /// Fetch room messages for a session
  func fetchRoomMessages(sessionID: UUID, limit: Int?, offset: Int?) async throws -> [RoomMessageDTO]

  /// Check for duplicate room message
  func isDuplicateRoomMessage(sessionID: UUID, deduplicationKey: String) async throws -> Bool

  /// Update room message status after send attempt
  func updateRoomMessageStatus(
    id: UUID,
    status: MessageStatus,
    ackCode: UInt32?,
    roundTripTime: UInt32?
  ) async throws

  /// Update room message retry status
  func updateRoomMessageRetryStatus(
    id: UUID,
    status: MessageStatus,
    retryAttempt: Int,
    maxRetryAttempts: Int
  ) async throws

  /// Increment unread message count for a room session
  func incrementRoomUnreadCount(_ sessionID: UUID) async throws

  /// Reset unread count to zero (called when user views conversation)
  func resetRoomUnreadCount(_ sessionID: UUID) async throws

  func searchRoomMessages(
    radioID: UUID,
    sessionID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit]
}

// MARK: - Default Parameter Values

public extension RoomPersisting {
  func hasRecentlyBlockedMessages(radioID: UUID, conversationID: UUID) async throws -> Bool {
    false
  }

  func searchRoomMessages(
    radioID: UUID,
    sessionID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    []
  }
}

extension RoomPersisting {
  /// Update room activity with nil sync timestamp (sort date only)
  func updateRoomActivity(_ sessionID: UUID) async throws {
    try await updateRoomActivity(sessionID, syncTimestamp: nil)
  }
}
