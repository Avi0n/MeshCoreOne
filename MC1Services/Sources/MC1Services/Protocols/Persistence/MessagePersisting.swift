import Foundation

/// Store operations for message rows and their pending-send queue entries.
public protocol MessagePersisting: Actor {
  // MARK: - Incoming Messages

  func captureReceiveScope(radioID: UUID, link: ReceiveScope.Lifetime) async throws -> ReceiveScope?

  func admitDirectMessage(
    _ message: MessageDTO,
    wireTextType: UInt8,
    contact: ContactDTO?,
    scope: ReceiveScope,
    preference: TextRulesPreference?
  ) async throws -> DirectMessageAdmission

  func shouldSuppressChannelMessage(
    _ message: MessageDTO,
    frame: ChannelMessage,
    datagramFields: (sender: String, body: String)?,
    channel: ChannelDTO,
    scope: ReceiveScope,
    preference: TextRulesPreference?
  ) async throws -> Bool

  // MARK: - Message Operations

  /// Check if a message with this deduplication key already exists for the given radio.
  ///
  /// Dedup is scoped per-radio because the content-based key is radio-agnostic, and two
  /// companion radios in the same area can receive the same over-the-air packet. Without
  /// the `radioID` filter the second radio's sync would be suppressed, leaving nothing to
  /// display when the user switches devices.
  func isDuplicateMessage(deduplicationKey: String, radioID: UUID) async throws -> Bool

  /// Same radio scope as `isDuplicateMessage`. A later flood copy with a distinct
  /// path attaches as an extra rather than being dropped.
  func fetchMessage(deduplicationKey: String, radioID: UUID) async throws -> MessageDTO?

  /// Save a new message
  func saveMessage(_ dto: MessageDTO) async throws

  /// Atomically admits one outgoing reaction and its durable send work.
  func admitOutgoingReaction(_ message: MessageDTO) async throws -> MessageDTO?

  /// Materializes the target badge only after this outgoing reaction is accepted.
  func completeOutgoingReaction(messageID: UUID) async throws -> ReactionAdmission?

  /// Saves only while the captured receive scope and any resolved channel identity are current.
  func saveReceivedChannelMessage(_ dto: MessageDTO, scope: ReceiveScope, conversationID: UUID?) async throws -> Bool

  /// Fetch a message by ID
  func fetchMessage(id: UUID) async throws -> MessageDTO?

  /// Fetch messages for a contact
  func fetchMessages(contactID: UUID, limit: Int, offset: Int) async throws -> [MessageDTO]

  /// Newest unread incoming message for a contact, or nil when none.
  /// Used to post a direct-message banner after orphan DMs are adopted to a
  /// contact that did not exist when they arrived.
  func newestUnreadIncomingMessage(contactID: UUID) async throws -> MessageDTO?

  /// Fetch messages for a channel
  func fetchMessages(radioID: UUID, channelIndex: UInt8, limit: Int, offset: Int) async throws -> [MessageDTO]

  /// Fetch the newest window for a contact: at least `floorLimit` rows,
  /// widened to every row with `sortDate` at or newer than `anchorSortDate`
  /// (nil means the floor alone). `hasMore` is whether older rows remain.
  func fetchMessageWindow(
    contactID: UUID,
    anchorSortDate: Date?,
    floorLimit: Int
  ) async throws -> (messages: [MessageDTO], hasMore: Bool)

  /// Fetch the newest window for a channel; see the contact variant.
  func fetchMessageWindow(
    radioID: UUID,
    channelIndex: UInt8,
    anchorSortDate: Date?,
    floorLimit: Int
  ) async throws -> (messages: [MessageDTO], hasMore: Bool)

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    contactID: UUID,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow?

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    channelIndex: UInt8,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow?

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage

  func searchDirectMessages(
    radioID: UUID,
    contactID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit]

  func searchChannelMessages(
    radioID: UUID,
    channelIndex: UInt8,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit]

  func searchAllMessages(
    radioID: UUID,
    query: ChatSearchQuery,
    includeDirect: Bool,
    includeChannels: Bool,
    includeRooms: Bool,
    limit: Int
  ) async throws -> [GlobalMessageSearchHit]

  /// Batch fetch last messages for multiple contacts in a single actor call.
  /// Avoids N actor hops when loading message previews for the conversation list.
  func fetchLastMessages(contactIDs: [UUID], limit: Int) throws -> [UUID: [MessageDTO]]

  /// Batch fetch last messages for multiple channels in a single actor call.
  /// Each tuple contains (radioID, channelIndex, id) where id is used as the dictionary key.
  func fetchLastChannelMessages(channels: [(radioID: UUID, channelIndex: UInt8, id: UUID)], limit: Int) throws -> [UUID: [MessageDTO]]

  /// Finds a channel message matching a parsed reaction
  func findChannelMessageForReaction(
    radioID: UUID,
    channelIndex: UInt8,
    parsedReaction: ParsedReaction,
    localNodeName: String?,
    limit: Int
  ) async throws -> MessageDTO?

  /// Fetches channel message candidates for meshcore-open reaction matching
  func fetchChannelMessageCandidates(
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> [MessageDTO]

  /// Fetches DM message candidates for meshcore-open reaction matching
  func fetchDMMessageCandidates(
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> [MessageDTO]

  /// Finds a DM message matching a reaction by hash
  func findDMMessageForReaction(
    radioID: UUID,
    contactID: UUID,
    messageHash: String,
    limit: Int
  ) async throws -> MessageDTO?

  /// Update message status
  func updateMessageStatus(id: UUID, status: MessageStatus) async throws

  /// Update message status unless delivery has already won the race.
  ///
  /// - Returns: `true` if the row's status was changed, `false` if no row was
  ///   updated (either the row is already `.delivered`, or no row exists for
  ///   the given `id`). Callers must gate failure side effects (e.g., the
  ///   `MessageStatusEvent.failed` broadcast, UI toasts) on the return value
  ///   so they do not surface a `.failed` event for a delivered or absent row.
  func updateMessageStatusUnlessDelivered(id: UUID, status: MessageStatus) async throws -> Bool

  /// Clear a spent retry-loop status back to `.sent`, leaving terminal rows
  /// untouched.
  ///
  /// Writes `.sent` only when the row is neither `.delivered` nor `.failed`,
  /// so a late ACK can still upgrade the surviving `.sent` row to `.delivered`
  /// while the expiry checker remains the single `.failed` writer.
  ///
  /// - Returns: `true` if the row moved to `.sent`, `false` if it was already
  ///   terminal (`.delivered`/`.failed`) or no row exists. Callers must gate
  ///   the `.sent` status broadcast on the return value.
  func clearRetryingToSent(id: UUID) async throws -> Bool

  /// Read-only diagnostic: whether an outgoing direct-message row persists
  /// `.sent` with this `ackCode`. Used to flag a stuck-`.sent` orphan (a DM
  /// that lost its `pendingAcks` entry to a teardown) when a late ACK arrives
  /// with no live pending entry. Observability only; never gates behavior.
  func hasOutgoingSentDM(ackCode: UInt32) async throws -> Bool

  /// Update message ACK info
  func updateMessageAck(id: UUID, ackCode: UInt32, status: MessageStatus, roundTripTime: UInt32?) async throws

  /// Update message retry status
  func updateMessageRetryStatus(id: UUID, status: MessageStatus, retryAttempt: Int, maxRetryAttempts: Int) async throws

  /// Update the exact wire text before a user-initiated MCOimg resend.
  func updateMessageText(id: UUID, text: String) async throws

  /// Update message timestamp (for resending)
  func updateMessageTimestamp(id: UUID, timestamp: UInt32) async throws

  /// Stores a direct-message timestamp immediately before its command.
  /// A `.delivered` row becomes `.pending`, and the previous timestamp is returned for rollback.
  func commitOutgoingDirectMessageTimestamp(id: UUID, timestamp: UInt32) async throws -> UInt32?

  /// Puts a delivered direct message back after a rejected command.
  /// Writes only while the row is still `.pending`. A row already `.delivered` is left unchanged.
  func restoreUnacceptedDeliveredDirectMessage(id: UUID, timestamp: UInt32) async throws -> Bool

  /// Updates a new channel send's timestamp and clears prior echo evidence in one turn.
  func prepareChannelMessageResend(id: UUID, timestamp: UInt32) async throws

  /// Mark a message as read
  func markMessageAsRead(id: UUID) async throws

  /// Update link preview data for a message
  func updateMessageLinkPreview(
    id: UUID,
    url: String?,
    title: String?,
    imageData: Data?,
    iconData: Data?,
    fetched: Bool
  ) throws

  // MARK: - Pending Sends

  /// Insert (or update if `dto.id` already exists) a pending send row using the sequence value from the DTO.
  func upsertPendingSend(_ dto: PendingSendDTO) async throws

  /// Insert a new pending send row, atomically assigning the next sequence number for the row's radio.
  /// Returns the assigned sequence number.
  func insertPendingSendAssigningSequence(_ dto: PendingSendDTO) async throws -> Int

  /// Atomically hands an accepted DM to durable ACK tracking, only while its original queue row remains current.
  func savePendingAcknowledgement(_ dto: PendingSendDTO, replacingPendingSendID: UUID?, markSent: Bool) async throws -> Bool

  /// Resolves only this durable ACK owner; a replacement retry row must remain untouched.
  func resolvePendingAcknowledgement(id: UUID, expectedDeadline: Date?, status: MessageStatus, ackCode: UInt32?, roundTripTime: UInt32?) async throws -> Bool

  /// Fetch all pending sends for a given radio, ordered by sequence ascending.
  func fetchPendingSends(radioID: UUID) async throws -> [PendingSendDTO]

  /// Delete a pending send by row id. No-op if the id is not present.
  func deletePendingSend(id: UUID) async throws

  /// Delete every pending send row whose `messageID` matches. No-op if no rows match.
  /// `messageID` is globally unique across all radios, so scoping by radio would be
  /// redundant and could miss stale rows from prior pairings.
  func deletePendingSendsForMessage(messageID: UUID) async throws

  /// `messageID` is globally unique.
  func hasPendingSend(messageID: UUID) async throws -> Bool

  /// Atomically restores eligible unsent DMs and increments the queued row's attempt count.
  /// Returns its ID and new count, or nil if none remains; callers park and retry persistence errors.
  @discardableResult
  func preparePendingSendAttempt(messageID: UUID) async throws -> (pendingSendID: UUID, attemptCount: Int)?

  /// Next attempt byte while this row is still queued work. Nil when the id is gone or already an ACK owner.
  func pendingSendWireAttempt(id: UUID) async throws -> UInt8?

  /// Records the next attempt byte only while this id is still queued work.
  func setPendingSendWireAttempt(id: UUID, to next: UInt8) async throws -> Bool

  /// Queued direct messages that already handed attempt bytes to the radio.
  /// The service hashes acknowledgement codes from these fields.
  func queuedDirectMessageWireAttempts() async throws -> [QueuedDirectMessageWireAttempt]

  /// Marks this queued direct message delivered and deletes its row.
  /// Skips a channel message, a row that already has a deadline, and a message already delivered.
  func deliverQueuedDirectMessage(
    pendingSendID: UUID,
    ackCode: UInt32,
    roundTripTime: UInt32?
  ) async throws -> MessageDTO?
}

// MARK: - Default Parameter Values

extension MessagePersisting {
  public func updateMessageText(id: UUID, text: String) async throws {
    guard var message = try await fetchMessage(id: id) else { return }
    message.text = text
    try await saveMessage(message)
  }

  /// Update message ACK info with no round-trip time
  func updateMessageAck(id: UUID, ackCode: UInt32, status: MessageStatus) async throws {
    try await updateMessageAck(id: id, ackCode: ackCode, status: status, roundTripTime: nil)
  }

  func restoreUnacceptedDeliveredDirectMessage(id: UUID, timestamp: UInt32) async throws -> Bool {
    false
  }

  /// Default no-op for lightweight stubs. Concrete stores override; the method
  /// must be `async throws` on the store so overload resolution does not pick
  /// this empty default over the real implementation.
  func newestUnreadIncomingMessage(contactID: UUID) async throws -> MessageDTO? {
    nil
  }

  func pendingSendWireAttempt(id: UUID) async throws -> UInt8? {
    nil
  }

  func queuedDirectMessageWireAttempts() async throws -> [QueuedDirectMessageWireAttempt] {
    []
  }

  func deliverQueuedDirectMessage(
    pendingSendID: UUID,
    ackCode: UInt32,
    roundTripTime: UInt32?
  ) async throws -> MessageDTO? {
    nil
  }
}

public extension MessagePersisting {
  func admitOutgoingReaction(_ message: MessageDTO) async throws -> MessageDTO? {
    nil
  }

  func completeOutgoingReaction(messageID: UUID) async throws -> ReactionAdmission? {
    nil
  }

  func saveReceivedChannelMessage(_ dto: MessageDTO, scope: ReceiveScope, conversationID: UUID?) async throws -> Bool {
    guard scope.isCurrent, scope.radioID == dto.radioID else { return false }
    try await saveMessage(dto)
    return true
  }

  func captureReceiveScope(radioID: UUID, link: ReceiveScope.Lifetime) async throws -> ReceiveScope? {
    guard link.isCurrent else { return nil }
    return ReceiveScope(radioID: radioID, link: link, partition: .init())
  }

  func admitDirectMessage(
    _ message: MessageDTO,
    wireTextType: UInt8,
    contact: ContactDTO?,
    scope: ReceiveScope,
    preference: TextRulesPreference?
  ) async throws -> DirectMessageAdmission {
    .discarded
  }

  func shouldSuppressChannelMessage(
    _ message: MessageDTO,
    frame: ChannelMessage,
    datagramFields: (sender: String, body: String)?,
    channel: ChannelDTO,
    scope: ReceiveScope,
    preference: TextRulesPreference?
  ) async throws -> Bool {
    false
  }

  func shouldSuppressChannelMessage(
    _ message: MessageDTO,
    frame: ChannelMessage,
    channel: ChannelDTO,
    scope: ReceiveScope,
    preference: TextRulesPreference?
  ) async throws -> Bool {
    try await shouldSuppressChannelMessage(
      message,
      frame: frame,
      datagramFields: nil,
      channel: channel,
      scope: scope,
      preference: preference
    )
  }

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    contactID: UUID,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    nil
  }

  func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    channelIndex: UInt8,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    nil
  }

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    MessageCursorPage(messages: [], hasMore: false, boundaryCursor: nil)
  }

  func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    MessageCursorPage(messages: [], hasMore: false, boundaryCursor: nil)
  }

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    MessageCursorPage(messages: [], hasMore: false, boundaryCursor: nil)
  }

  func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    MessageCursorPage(messages: [], hasMore: false, boundaryCursor: nil)
  }

  func searchDirectMessages(
    radioID: UUID,
    contactID: UUID,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    []
  }

  func searchChannelMessages(
    radioID: UUID,
    channelIndex: UInt8,
    query: ChatSearchQuery,
    limit: Int
  ) async throws -> [ConversationSearchHit] {
    []
  }

  func searchAllMessages(
    radioID: UUID,
    query: ChatSearchQuery,
    includeDirect: Bool,
    includeChannels: Bool,
    includeRooms: Bool,
    limit: Int
  ) async throws -> [GlobalMessageSearchHit] {
    []
  }
}
