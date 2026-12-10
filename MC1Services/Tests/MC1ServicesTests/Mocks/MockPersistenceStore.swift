import Foundation
@testable import MC1Services
import MeshCore

/// Mock implementation of PersistenceStoreProtocol for testing.
///
/// Uses in-memory storage for all data. Configure by adding items to the
/// storage dictionaries or setting stubbed errors.
public actor MockPersistenceStore: PersistenceStoreProtocol {
  // MARK: - In-Memory Storage

  public var messages: [UUID: MessageDTO] = [:]
  public var contacts: [UUID: ContactDTO] = [:]
  public var avatarsByPublicKey: [Data: Data] = [:]
  public var channels: [UUID: ChannelDTO] = [:]
  public var debugLogEntries: [DebugLogEntryDTO] = []

  // MARK: - Stubbed Errors

  public var stubbedSaveMessageError: Error?
  public var stubbedFetchMessageError: Error?
  public var stubbedUpdateMessageStatusError: Error?
  public var stubbedResolvePendingAcknowledgementError: Error?
  public var stubbedSaveContactError: Error?
  var stubbedUpdateContactLastMessageError: Error?
  public var stubbedFetchContactError: Error?
  public var stubbedFetchContactPublicKeysError: Error?
  public var stubbedDeleteContactError: Error?
  public var stubbedTouchContactHeardError: Error?
  public var stubbedSaveChannelError: Error?
  public var stubbedFetchChannelError: Error?
  public var stubbedDeleteChannelError: Error?
  public var stubbedDebugLogError: Error?

  // MARK: - Recorded Invocations

  public private(set) var savedMessages: [MessageDTO] = []
  public private(set) var savedContacts: [ContactDTO] = []
  public private(set) var savedChannels: [ChannelDTO] = []
  public private(set) var deletedContactIDs: [UUID] = []
  public private(set) var deletedChannelIDs: [UUID] = []
  public private(set) var deletedMessagesForContactIDs: [UUID] = []
  public private(set) var deletedMessagesForChannelCalls: [(radioID: UUID, channelIndex: UInt8)] = []
  public private(set) var deletedChannelMessagesFromSenderCalls: [(senderName: String, radioID: UUID)] = []
  public private(set) var updatedMessageStatuses: [(id: UUID, status: MessageStatus)] = []
  public private(set) var updatedMessageAcks: [(id: UUID, ackCode: UInt32, status: MessageStatus, roundTripTime: UInt32?)] = []
  public private(set) var resolvePendingAcknowledgementCallCount = 0
  private var resolvePendingAcknowledgementObserver: (@Sendable () async -> Void)?
  private var resolvePendingAcknowledgementCompletionObserver: (@Sendable () async -> Void)?
  private var updateMessageAckObserver: (@Sendable (MessageStatus) async -> Void)?

  // MARK: - Initialization

  public init() {}

  // MARK: - Stub Configuration

  public func setStubbedUpdateMessageStatusError(_ error: Error?) {
    stubbedUpdateMessageStatusError = error
  }

  public func setStubbedResolvePendingAcknowledgementError(_ error: Error?) {
    stubbedResolvePendingAcknowledgementError = error
  }

  public func setResolvePendingAcknowledgementObserver(_ observer: (@Sendable () async -> Void)?) {
    resolvePendingAcknowledgementObserver = observer
  }

  public func setResolvePendingAcknowledgementCompletionObserver(_ observer: (@Sendable () async -> Void)?) {
    resolvePendingAcknowledgementCompletionObserver = observer
  }

  public func setUpdateMessageAckObserver(_ observer: (@Sendable (MessageStatus) async -> Void)?) {
    updateMessageAckObserver = observer
  }

  public func setStubbedUpdateContactLastMessageError(_ error: Error?) {
    stubbedUpdateContactLastMessageError = error
  }

  public func setStubbedFetchContactError(_ error: Error?) {
    stubbedFetchContactError = error
  }

  public func setStubbedSaveContactError(_ error: Error?) {
    stubbedSaveContactError = error
  }

  public func setStubbedTouchContactHeardError(_ error: Error?) {
    stubbedTouchContactHeardError = error
  }

  public func setStubbedDeleteContactError(_ error: Error?) {
    stubbedDeleteContactError = error
  }

  public func setStubbedDebugLogError(_ error: Error?) {
    stubbedDebugLogError = error
  }

  // MARK: - Message Operations

  public func isDuplicateMessage(deduplicationKey: String, radioID: UUID) async throws -> Bool {
    messages.values.contains { $0.deduplicationKey == deduplicationKey && $0.radioID == radioID }
  }

  public func fetchMessage(deduplicationKey: String, radioID: UUID) async throws -> MessageDTO? {
    messages.values.first { $0.deduplicationKey == deduplicationKey && $0.radioID == radioID }
  }

  public func saveMessage(_ dto: MessageDTO) async throws {
    savedMessages.append(dto)
    if let error = stubbedSaveMessageError {
      throw error
    }
    messages[dto.id] = dto
  }

  public func fetchMessage(id: UUID) async throws -> MessageDTO? {
    if let error = stubbedFetchMessageError {
      throw error
    }
    return messages[id]
  }

  public func fetchLastMessages(contactIDs: [UUID], limit: Int) throws -> [UUID: [MessageDTO]] {
    if let error = stubbedFetchMessageError { throw error }
    var result: [UUID: [MessageDTO]] = [:]
    for contactID in contactIDs {
      let filtered = messages.values.filter { $0.contactID == contactID }
        .sorted { $0.timestamp < $1.timestamp }
      result[contactID] = Array(filtered.prefix(limit))
    }
    return result
  }

  public func fetchLastChannelMessages(channels: [(radioID: UUID, channelIndex: UInt8, id: UUID)], limit: Int) throws -> [UUID: [MessageDTO]] {
    if let error = stubbedFetchMessageError { throw error }
    var result: [UUID: [MessageDTO]] = [:]
    for channel in channels {
      let filtered = messages.values.filter { $0.radioID == channel.radioID && $0.channelIndex == channel.channelIndex }
        .sorted { $0.timestamp < $1.timestamp }
      result[channel.id] = Array(filtered.prefix(limit))
    }
    return result
  }

  public func fetchMessages(contactID: UUID, limit: Int, offset: Int) async throws -> [MessageDTO] {
    if let error = stubbedFetchMessageError {
      throw error
    }
    let filtered = messages.values.filter { $0.contactID == contactID }
      .sorted { $0.timestamp < $1.timestamp }
    return Array(filtered.dropFirst(offset).prefix(limit))
  }

  public func newestUnreadIncomingMessage(contactID: UUID) async throws -> MessageDTO? {
    messages.values
      .filter { $0.contactID == contactID && $0.direction == .incoming && !$0.isRead }
      .max { $0.sortDate < $1.sortDate }
  }

  public func fetchMessages(radioID: UUID, channelIndex: UInt8, limit: Int, offset: Int) async throws -> [MessageDTO] {
    if let error = stubbedFetchMessageError {
      throw error
    }
    let filtered = messages.values.filter { $0.radioID == radioID && $0.channelIndex == channelIndex }
      .sorted { $0.timestamp < $1.timestamp }
    return Array(filtered.dropFirst(offset).prefix(limit))
  }

  public func fetchMessageWindow(
    contactID: UUID,
    anchorSortDate: Date?,
    floorLimit: Int
  ) async throws -> (messages: [MessageDTO], hasMore: Bool) {
    try windowFrom(
      messages.values.filter { $0.contactID == contactID },
      anchorSortDate: anchorSortDate,
      floorLimit: floorLimit
    )
  }

  public func fetchMessageWindow(
    radioID: UUID,
    channelIndex: UInt8,
    anchorSortDate: Date?,
    floorLimit: Int
  ) async throws -> (messages: [MessageDTO], hasMore: Bool) {
    try windowFrom(
      messages.values.filter { $0.radioID == radioID && $0.channelIndex == channelIndex },
      anchorSortDate: anchorSortDate,
      floorLimit: floorLimit
    )
  }

  private func windowFrom(
    _ candidates: some Sequence<MessageDTO>,
    anchorSortDate: Date?,
    floorLimit: Int
  ) throws -> (messages: [MessageDTO], hasMore: Bool) {
    if let error = stubbedFetchMessageError {
      throw error
    }
    let newestFirst = candidates.sorted {
      if $0.sortDate != $1.sortDate { return $0.sortDate > $1.sortDate }
      if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
      return $0.createdAt > $1.createdAt
    }
    let limit: Int = if let anchorSortDate {
      max(floorLimit, newestFirst.filter { $0.sortDate >= anchorSortDate }.count)
    } else {
      floorLimit
    }
    let fetched = Array(newestFirst.prefix(limit + 1))
    let hasMore = fetched.count > limit
    let window = hasMore ? Array(fetched.dropLast()) : fetched
    return (MessageDTO.reorderSameSenderClusters(Array(window.reversed())), hasMore)
  }

  public func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    contactID: UUID,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    try centeredWindowFrom(
      messages.values.filter { $0.radioID == radioID && $0.contactID == contactID && $0.channelIndex == nil },
      messageID: messageID,
      isDM: true,
      olderCount: olderCount,
      newerCount: newerCount
    )
  }

  public func fetchCenteredMessageWindow(
    messageID: UUID,
    radioID: UUID,
    channelIndex: UInt8,
    olderCount: Int,
    newerCount: Int
  ) async throws -> CenteredMessageWindow? {
    try centeredWindowFrom(
      messages.values.filter { $0.radioID == radioID && $0.channelIndex == channelIndex },
      messageID: messageID,
      isDM: false,
      olderCount: olderCount,
      newerCount: newerCount
    )
  }

  public func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    try cursorPageFrom(
      messages.values.filter { $0.radioID == radioID && $0.contactID == contactID && $0.channelIndex == nil },
      cursor: cursor,
      older: true,
      limit: limit
    )
  }

  public func fetchMessagesOlderThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    try cursorPageFrom(
      messages.values.filter { $0.radioID == radioID && $0.channelIndex == channelIndex },
      cursor: cursor,
      older: true,
      limit: limit
    )
  }

  public func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> MessageCursorPage {
    try cursorPageFrom(
      messages.values.filter { $0.radioID == radioID && $0.contactID == contactID && $0.channelIndex == nil },
      cursor: cursor,
      older: false,
      limit: limit
    )
  }

  public func fetchMessagesNewerThan(
    cursor: MessagePageCursor,
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> MessageCursorPage {
    try cursorPageFrom(
      messages.values.filter { $0.radioID == radioID && $0.channelIndex == channelIndex },
      cursor: cursor,
      older: false,
      limit: limit
    )
  }

  private func centeredWindowFrom(
    _ candidates: some Sequence<MessageDTO>,
    messageID: UUID,
    isDM: Bool,
    olderCount: Int,
    newerCount: Int
  ) throws -> CenteredMessageWindow? {
    if let error = stubbedFetchMessageError {
      throw error
    }
    let ordered = candidates
      .sorted { MessagePageCursor(from: $0).isOlder(than: MessagePageCursor(from: $1)) }
    guard let targetIndex = ordered.firstIndex(where: { $0.id == messageID }),
          !ordered[targetIndex].isHiddenOutgoingReaction(isDM: isDM) else { return nil }
    let startIndex = max(0, targetIndex - max(0, olderCount))
    let endIndex = min(ordered.count - 1, targetIndex + max(0, newerCount))
    let slice = Array(ordered[startIndex...endIndex])
    let bounds = MessagePageCursor.boundaries(in: slice)
    return CenteredMessageWindow(
      messages: MessageDTO.reorderSameSenderClusters(slice),
      hasMoreOlder: startIndex > 0,
      hasMoreNewer: endIndex < ordered.count - 1,
      oldestCursor: bounds.oldest,
      newestCursor: bounds.newest
    )
  }

  private func cursorPageFrom(
    _ candidates: some Sequence<MessageDTO>,
    cursor: MessagePageCursor,
    older: Bool,
    limit: Int
  ) throws -> MessageCursorPage {
    if let error = stubbedFetchMessageError {
      throw error
    }
    if older {
      let filtered = candidates
        .filter { MessagePageCursor(from: $0).isOlder(than: cursor) }
        .sorted { MessagePageCursor(from: $0).isNewer(than: MessagePageCursor(from: $1)) }
      let hasMore = filtered.count > limit
      let slice = Array(filtered.prefix(limit).reversed())
      let bounds = MessagePageCursor.boundaries(in: slice)
      return MessageCursorPage(
        messages: MessageDTO.reorderSameSenderClusters(slice),
        hasMore: hasMore,
        boundaryCursor: bounds.oldest
      )
    } else {
      let filtered = candidates
        .filter { MessagePageCursor(from: $0).isNewer(than: cursor) }
        .sorted { MessagePageCursor(from: $0).isOlder(than: MessagePageCursor(from: $1)) }
      let hasMore = filtered.count > limit
      let slice = Array(filtered.prefix(limit))
      let bounds = MessagePageCursor.boundaries(in: slice)
      return MessageCursorPage(
        messages: MessageDTO.reorderSameSenderClusters(slice),
        hasMore: hasMore,
        boundaryCursor: bounds.newest
      )
    }
  }

  public func findChannelMessageForReaction(
    radioID: UUID,
    channelIndex: UInt8,
    parsedReaction: ParsedReaction,
    localNodeName: String?,
    limit: Int
  ) async throws -> MessageDTO? {
    let wanted = ChannelReactionTarget(senderName: parsedReaction.targetSender, messageHash: parsedReaction.messageHash)
    let candidates = try await fetchChannelMessageCandidates(
      radioID: radioID,
      channelIndex: channelIndex,
      limit: limit
    )
    return candidates.first { $0.channelReactionTarget(localNodeName: localNodeName) == wanted }
  }

  public func fetchChannelMessageCandidates(
    radioID: UUID,
    channelIndex: UInt8,
    limit: Int
  ) async throws -> [MessageDTO] {
    if let error = stubbedFetchMessageError {
      throw error
    }

    return messages.values.filter {
      $0.radioID == radioID &&
        $0.channelIndex == channelIndex
    }
    .sorted { $0.createdAt > $1.createdAt }
    .prefix(limit)
    .map(\.self)
  }

  public func fetchDMMessageCandidates(
    radioID: UUID,
    contactID: UUID,
    limit: Int
  ) async throws -> [MessageDTO] {
    if let error = stubbedFetchMessageError {
      throw error
    }

    return messages.values.filter {
      $0.radioID == radioID &&
        $0.contactID == contactID
    }
    .sorted { $0.createdAt > $1.createdAt }
    .prefix(limit)
    .map(\.self)
  }

  public func findDMMessageForReaction(
    radioID: UUID,
    contactID: UUID,
    messageHash: String,
    limit: Int
  ) async throws -> MessageDTO? {
    let candidates = try await fetchDMMessageCandidates(
      radioID: radioID,
      contactID: contactID,
      limit: limit
    )

    for candidate in candidates {
      // Skip messages that are themselves reactions
      if ReactionParser.isReactionText(candidate.text, isDM: true) { continue }

      let hash = ReactionParser.generateMessageHash(
        text: candidate.text,
        timestamp: candidate.reactionTimestamp
      )
      if hash == messageHash {
        return candidate
      }
    }

    return nil
  }

  public func updateMessageStatus(id: UUID, status: MessageStatus) async throws {
    updatedMessageStatuses.append((id: id, status: status))
    if let error = stubbedUpdateMessageStatusError {
      throw error
    }
    if var message = messages[id] {
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts
      )
    }
  }

  public func updateMessageStatusUnlessDelivered(id: UUID, status: MessageStatus) async throws -> Bool {
    guard let message = messages[id], message.status != .delivered else { return false }
    try await updateMessageStatus(id: id, status: status)
    return true
  }

  public func clearRetryingToSent(id: UUID) async throws -> Bool {
    guard let message = messages[id],
          message.status != .delivered,
          message.status != .failed else { return false }
    try await updateMessageStatus(id: id, status: .sent)
    return true
  }

  public func hasOutgoingSentDM(ackCode: UInt32) async throws -> Bool {
    messages.values.contains {
      $0.ackCode == ackCode && $0.status == .sent && $0.direction == .outgoing && $0.channelIndex == nil
    }
  }

  public func updateMessageAck(id: UUID, ackCode: UInt32, status: MessageStatus, roundTripTime: UInt32?) async throws {
    updatedMessageAcks.append((id: id, ackCode: ackCode, status: status, roundTripTime: roundTripTime))
    await updateMessageAckObserver?(status)
    if let error = stubbedUpdateMessageStatusError {
      throw error
    }
    if var message = messages[id] {
      // Mirror PersistenceStore.updateMessageAck: a terminal row
      // (.delivered/.failed) is not flipped by a late ACK; only the
      // legitimate .sent -> .delivered upgrade is allowed through.
      if message.status == .delivered || message.status == .failed, status != message.status { return }
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: status,
        textType: message.textType,
        ackCode: ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: roundTripTime,
        heardRepeats: message.heardRepeats,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts
      )
    }
  }

  public func updateMessageRetryStatus(id: UUID, status: MessageStatus, retryAttempt: Int, maxRetryAttempts: Int) async throws {
    if let error = stubbedUpdateMessageStatusError {
      throw error
    }
    // Mirror PersistenceStore: a terminal row (.delivered/.failed) is not
    // overwritten by a stale retry iteration.
    if let message = messages[id], message.status != .delivered, message.status != .failed {
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        sendCount: message.sendCount,
        retryAttempt: retryAttempt,
        maxRetryAttempts: maxRetryAttempts
      )
    }
  }

  public func commitOutgoingDirectMessageTimestamp(id: UUID, timestamp: UInt32) async throws -> UInt32? {
    guard var message = messages[id] else { return nil }
    let replacedTimestamp = message.status == .delivered ? message.timestamp : nil
    message.timestamp = timestamp
    if replacedTimestamp != nil {
      message.status = .pending
    }
    messages[id] = message
    return replacedTimestamp
  }

  public func restoreUnacceptedDeliveredDirectMessage(id: UUID, timestamp: UInt32) async throws -> Bool {
    guard var message = messages[id] else { return false }
    if message.status == .delivered { return true }
    guard message.status == .pending else { return false }
    message.timestamp = timestamp
    message.status = .delivered
    messages[id] = message
    for row in pendingSends.values where row.messageID == id && row.ackDeadline == nil {
      pendingSends[row.id] = replacingAttemptCount(row, with: PersistenceStore.initialAttemptCount)
    }
    return true
  }

  private func replacingAttemptCount(_ row: PendingSendDTO, with attemptCount: Int) -> PendingSendDTO {
    PendingSendDTO(
      id: row.id,
      radioID: row.radioID,
      messageID: row.messageID,
      kind: row.kind,
      contactID: row.contactID,
      channelIndex: row.channelIndex,
      isResend: row.isResend,
      messageText: row.messageText,
      messageTimestamp: row.messageTimestamp,
      localNodeName: row.localNodeName,
      sequence: row.sequence,
      enqueuedAt: row.enqueuedAt,
      attemptCount: attemptCount,
      nextWireAttempt: row.nextWireAttempt,
      ackCodes: row.ackCodes,
      ackSentAt: row.ackSentAt,
      ackDeadline: row.ackDeadline,
      isSingleAttempt: row.isSingleAttempt
    )
  }

  public func updateMessageTimestamp(id: UUID, timestamp: UInt32) async throws {
    if let message = messages[id] {
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: message.status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        sendCount: message.sendCount,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts
      )
    }
  }

  public func prepareChannelMessageResend(id: UUID, timestamp: UInt32) async throws {
    guard var message = messages[id] else { throw PersistenceStoreError.messageNotFound }
    message.timestamp = timestamp
    message.heardRepeats = 0
    repeatRows.removeAll { $0.messageID == id }
    messages[id] = message
  }

  public func markMessageAsRead(id: UUID) async throws {
    if var message = messages[id] {
      message.isRead = true
      messages[id] = message
    }
  }

  public func updateMessageLinkPreview(
    id: UUID,
    url: String?,
    title: String?,
    imageData: Data?,
    iconData: Data?,
    fetched: Bool
  ) throws {
    if let message = messages[id] {
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: message.status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts,
        linkPreviewURL: url,
        linkPreviewTitle: title,
        linkPreviewImageData: imageData,
        linkPreviewIconData: iconData,
        linkPreviewFetched: fetched
      )
    }
  }

  // MARK: - Contact Operations

  public func fetchContacts(radioID: UUID) async throws -> [ContactDTO] {
    if let error = stubbedFetchContactError {
      throw error
    }
    return Array(contacts.values.filter { $0.radioID == radioID })
  }

  public func fetchConversations(radioID: UUID) async throws -> [ContactDTO] {
    if let error = stubbedFetchContactError {
      throw error
    }
    return contacts.values
      .filter { $0.radioID == radioID && $0.lastMessageDate != nil }
      .sorted { ($0.lastMessageDate ?? .distantPast) > ($1.lastMessageDate ?? .distantPast) }
  }

  /// 1-based `fetchContact(id:)` call that throws once. Arms only that read, so a
  /// later fetch can fail after an earlier read and a successful save.
  private var failFetchContactIDOnCall: Int?
  private var fetchContactIDCallCount = 0

  public func failFetchContactID(onCall call: Int) {
    fetchContactIDCallCount = 0
    failFetchContactIDOnCall = call
  }

  public func fetchContact(id: UUID) async throws -> ContactDTO? {
    fetchContactIDCallCount += 1
    if failFetchContactIDOnCall == fetchContactIDCallCount {
      failFetchContactIDOnCall = nil
      throw PersistenceStoreError.contactNotFound
    }
    if let error = stubbedFetchContactError {
      throw error
    }
    return contacts[id]
  }

  public func fetchContact(radioID: UUID, publicKey: Data) async throws -> ContactDTO? {
    if let error = stubbedFetchContactError {
      throw error
    }
    return contacts.values.first { $0.radioID == radioID && $0.publicKey == publicKey }
  }

  public func fetchContact(radioID: UUID, publicKeyPrefix: Data) async throws -> ContactDTO? {
    if let error = stubbedFetchContactError {
      throw error
    }
    return contacts.values.first { $0.radioID == radioID && $0.publicKey.prefix(6) == publicKeyPrefix }
  }

  public func fetchContactPublicKeysByPrefix(radioID: UUID) async throws -> [UInt8: [Data]] {
    if let error = stubbedFetchContactError {
      throw error
    }
    var result: [UInt8: [Data]] = [:]
    for contact in contacts.values {
      guard contact.radioID == radioID, contact.publicKey.count >= 1 else { continue }
      let prefix = contact.publicKey[0]
      result[prefix, default: []].append(contact.publicKey)
    }
    return result
  }

  public func findContactNameByKeyPrefix(_ prefix: Data) async throws -> String? {
    if let error = stubbedFetchContactError {
      throw error
    }
    return contacts.values.first { $0.publicKey.prefix(prefix.count) == prefix }?.displayName
  }

  /// When true, the next `saveContact(radioID:from:)` suspends until `releaseSaveContact()`.
  private var saveContactHoldRequested = false
  private var saveContactHoldContinuation: CheckedContinuation<Void, Never>?

  /// Number of completed `saveContact(radioID:from:)` calls (post-hold). Tests wait on
  /// this after `releaseSaveContact()` so commit/rollback assertions are not racy.
  public private(set) var saveContactCompletedCount = 0

  /// Causes the next frame `saveContact` to suspend until `releaseSaveContact()`.
  public func holdNextSaveContact() {
    saveContactHoldRequested = true
  }

  /// Releases a held `saveContact(radioID:from:)`.
  public func releaseSaveContact() {
    if let continuation = saveContactHoldContinuation {
      saveContactHoldContinuation = nil
      continuation.resume()
    }
    saveContactHoldRequested = false
  }

  /// Whether a frame `saveContact` is currently suspended on the hold gate.
  public var isSaveContactHeld: Bool {
    saveContactHoldContinuation != nil
  }

  @discardableResult
  public func saveContact(radioID: UUID, from frame: ContactFrame) async throws -> (id: UUID, isNew: Bool) {
    if saveContactHoldRequested {
      saveContactHoldRequested = false
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        saveContactHoldContinuation = continuation
      }
    }
    defer { saveContactCompletedCount += 1 }
    if let error = stubbedSaveContactError {
      throw error
    }
    // Check if contact already exists
    if let existing = contacts.values.first(where: { $0.radioID == radioID && $0.publicKey == frame.publicKey }) {
      return (id: existing.id, isNew: false)
    }
    let id = UUID()
    let dto = ContactDTO(
      id: id,
      radioID: radioID,
      publicKey: frame.publicKey,
      name: frame.name,
      typeRawValue: frame.typeRawValue,
      flags: frame.flags,
      outPathLength: frame.outPathLength,
      outPath: frame.outPath,
      lastAdvertTimestamp: frame.lastAdvertTimestamp,
      latitude: frame.latitude,
      longitude: frame.longitude,
      lastModified: frame.lastModified,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0,
      avatarImageData: avatarsByPublicKey[frame.publicKey]
    )
    contacts[id] = dto
    savedContacts.append(dto)
    return (id: id, isNew: true)
  }

  public var touchContactHeardCalls: [(radioID: UUID, publicKey: Data, date: Date)] = []

  @discardableResult
  public func touchContactHeard(radioID: UUID, publicKey: Data, at date: Date) async throws -> Bool {
    touchContactHeardCalls.append((radioID, publicKey, date))
    if let error = stubbedTouchContactHeardError {
      throw error
    }
    let stamp = UInt32(date.timeIntervalSince1970)
    guard let existing = contacts.values.first(where: { $0.radioID == radioID && $0.publicKey == publicKey }) else {
      return false
    }
    let merged = max(existing.lastHeardTimestamp ?? 0, stamp)
    contacts[existing.id] = ContactDTO(
      id: existing.id,
      radioID: existing.radioID,
      publicKey: existing.publicKey,
      name: existing.name,
      typeRawValue: existing.typeRawValue,
      flags: existing.flags,
      outPathLength: existing.outPathLength,
      outPath: existing.outPath,
      lastAdvertTimestamp: existing.lastAdvertTimestamp,
      latitude: existing.latitude,
      longitude: existing.longitude,
      lastModified: existing.lastModified,
      lastHeardTimestamp: merged,
      nickname: existing.nickname,
      isBlocked: existing.isBlocked,
      isMuted: existing.isMuted,
      isFavorite: existing.isFavorite,
      lastMessageDate: existing.lastMessageDate,
      unreadCount: existing.unreadCount,
      unreadMentionCount: existing.unreadMentionCount,
      ocvPreset: existing.ocvPreset,
      customOCVArrayString: existing.customOCVArrayString,
      avatarImageData: existing.avatarImageData
    )
    // Mirrors PersistenceStore: a known contact without a Discover row gets one.
    let node: DiscoveredNodeDTO = if let existingNode = discoveredNodes.values.first(
      where: { $0.radioID == radioID && $0.publicKey == publicKey }
    ) {
      existingNode
    } else {
      try await upsertDiscoveredNode(radioID: radioID, from: existing.toContactFrame()).node
    }
    discoveredNodes[node.id] = DiscoveredNodeDTO(
      id: node.id,
      radioID: node.radioID,
      publicKey: node.publicKey,
      name: node.name,
      typeRawValue: node.typeRawValue,
      lastHeard: date,
      lastAdvertTimestamp: node.lastAdvertTimestamp,
      latitude: node.latitude,
      longitude: node.longitude,
      outPathLength: node.outPathLength,
      outPath: node.outPath,
      inboundHopCount: node.inboundHopCount,
      inboundHopAdvertTimestamp: node.inboundHopAdvertTimestamp
    )
    return true
  }

  public func saveContact(_ dto: ContactDTO) async throws {
    savedContacts.append(dto)
    if let error = stubbedSaveContactError {
      throw error
    }
    if let avatarData = dto.avatarImageData, !avatarData.isEmpty {
      contacts[dto.id] = dto
      syncSharedAvatar(avatarData, for: dto.publicKey)
    } else {
      contacts[dto.id] = replacing(dto, avatarImageData: .some(avatarsByPublicKey[dto.publicKey]))
    }
  }

  public func insertContactIfAbsent(
    radioID: UUID,
    from frame: ContactFrame
  ) async throws -> (id: UUID, isNew: Bool) {
    if let existing = contacts.values.first(where: { $0.radioID == radioID && $0.publicKey == frame.publicKey }) {
      return (id: existing.id, isNew: false)
    }
    let contact = ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: frame.publicKey,
      name: frame.name,
      typeRawValue: frame.typeRawValue,
      flags: frame.flags,
      outPathLength: frame.outPathLength,
      outPath: frame.outPath,
      lastAdvertTimestamp: frame.lastAdvertTimestamp,
      latitude: frame.latitude,
      longitude: frame.longitude,
      lastModified: frame.lastModified,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: (frame.flags & ContactFlags.favorite.rawValue) != 0,
      lastMessageDate: nil,
      unreadCount: 0,
      avatarImageData: avatarsByPublicKey[frame.publicKey]
    )
    contacts[contact.id] = contact
    return (id: contact.id, isNew: true)
  }

  public func updateContactLocalPreferences(
    contactID: UUID,
    nickname: ContactNicknameUpdate,
    isBlocked: Bool?,
    isFavorite: Bool?,
    clearRemoteCLI: Bool
  ) async throws -> ContactPreferenceCommit {
    guard var contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    switch nickname {
    case .unchanged:
      break
    case .clear:
      contact = replacing(contact, nickname: .some(nil))
    case let .set(value):
      contact = replacing(contact, nickname: .some(value))
    }
    var blockTransition = ContactPreferenceCommit.BlockTransition.none
    if let isBlocked {
      if isBlocked, !contact.isBlocked {
        blockTransition = .blocked
        contact = replacing(contact, isBlocked: true, unreadCount: 0)
      } else if !isBlocked, contact.isBlocked {
        blockTransition = .unblocked
        contact = replacing(contact, isBlocked: false)
      } else {
        contact = replacing(contact, isBlocked: isBlocked)
      }
    }
    if let isFavorite {
      contact = replacing(contact, isFavorite: isFavorite)
    }
    if clearRemoteCLI {
      contact = replacing(
        contact,
        flags: contact.flags & ~ContactFlags.remoteCLIAllowed.rawValue
      )
    }
    contacts[contactID] = contact
    return ContactPreferenceCommit(contact: contact, blockTransition: blockTransition)
  }

  public func updateContactOCVSettings(
    contactID: UUID,
    preset: String,
    customArray: String?
  ) async throws -> ContactDTO {
    guard let contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    let updated = replacing(contact, ocvPreset: preset, customOCVArrayString: .some(customArray))
    contacts[contactID] = updated
    return updated
  }

  public func updateContactAvatar(contactID: UUID, imageData: Data?) async throws -> ContactDTO {
    guard let contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    syncSharedAvatar(imageData, for: contact.publicKey)
    return contacts[contactID]!
  }

  private func syncSharedAvatar(_ data: Data?, for publicKey: Data) {
    let normalized = data.flatMap { $0.isEmpty ? nil : $0 }
    if let normalized {
      avatarsByPublicKey[publicKey] = normalized
    } else {
      avatarsByPublicKey.removeValue(forKey: publicKey)
    }
    for (id, contact) in contacts where contact.publicKey == publicKey {
      contacts[id] = replacing(contact, avatarImageData: .some(normalized))
    }
  }

  public func updateWatchlistMembership(
    contactID: UUID,
    radioID: UUID,
    isMember: Bool
  ) async throws -> ContactDTO {
    guard let contact = contacts[contactID], contact.radioID == radioID else {
      throw PersistenceStoreError.contactNotFound
    }
    guard contact.supportsWatchlist else {
      throw PersistenceStoreError.invalidData
    }
    if isMember, contact.typeRawValue == ContactType.chat.rawValue,
       let selfKey = devices[radioID]?.publicKey,
       VContactIdentity.isVContact(publicKey: contact.publicKey, selfPublicKey: selfKey) {
      throw PersistenceStoreError.invalidData
    }
    let updated = replacing(contact, isMyNode: isMember)
    contacts[contactID] = updated
    return updated
  }

  public func updateContactFavorite(contactID: UUID, isFavorite: Bool) async throws -> ContactDTO {
    if let error = stubbedSaveContactError {
      throw error
    }
    guard let contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    let flags = isFavorite
      ? contact.flags | ContactFlags.favorite.rawValue
      : contact.flags & ~ContactFlags.favorite.rawValue
    let updated = replacing(contact, flags: flags, isFavorite: isFavorite)
    contacts[contactID] = updated
    return updated
  }

  public private(set) var updateContactTelemetryPermissionsCallCount = 0

  public func updateContactTelemetryPermissions(
    contactID: UUID,
    telemetryBits: MeshCore.ContactFlags
  ) async throws -> ContactDTO {
    updateContactTelemetryPermissionsCallCount += 1
    guard let contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    let masked = telemetryBits.intersection(.telemetryAll).rawValue
    let flags = (contact.flags & ~ContactFlags.telemetryAll.rawValue) | masked
    let updated = replacing(contact, flags: flags)
    contacts[contactID] = updated
    return updated
  }

  public func updateContactRemoteCLIPermission(contactID: UUID, granted: Bool) async throws -> ContactDTO {
    guard let contact = contacts[contactID] else { throw PersistenceStoreError.contactNotFound }
    let flags = granted
      ? contact.flags | ContactFlags.remoteCLIAllowed.rawValue
      : contact.flags & ~ContactFlags.remoteCLIAllowed.rawValue
    let updated = replacing(contact, flags: flags)
    contacts[contactID] = updated
    return updated
  }

  public func updateContactRoute(
    radioID: UUID,
    publicKey: Data,
    outPathLength: UInt8,
    outPath: Data
  ) async throws -> ContactDTO? {
    guard let match = contacts.values.first(where: { $0.radioID == radioID && $0.publicKey == publicKey }) else {
      return nil
    }
    let updated = replacing(match, outPathLength: outPathLength, outPath: outPath)
    contacts[match.id] = updated
    return updated
  }

  private func replacing(
    _ contact: ContactDTO,
    flags: UInt8? = nil,
    outPathLength: UInt8? = nil,
    outPath: Data? = nil,
    nickname: String?? = nil,
    isBlocked: Bool? = nil,
    isFavorite: Bool? = nil,
    unreadCount: Int? = nil,
    ocvPreset: String? = nil,
    customOCVArrayString: String?? = nil,
    avatarImageData: Data?? = nil,
    isMyNode: Bool? = nil
  ) -> ContactDTO {
    ContactDTO(
      id: contact.id,
      radioID: contact.radioID,
      publicKey: contact.publicKey,
      name: contact.name,
      typeRawValue: contact.typeRawValue,
      flags: flags ?? contact.flags,
      outPathLength: outPathLength ?? contact.outPathLength,
      outPath: outPath ?? contact.outPath,
      lastAdvertTimestamp: contact.lastAdvertTimestamp,
      latitude: contact.latitude,
      longitude: contact.longitude,
      lastModified: contact.lastModified,
      lastHeardTimestamp: contact.lastHeardTimestamp,
      nickname: nickname ?? contact.nickname,
      isBlocked: isBlocked ?? contact.isBlocked,
      isMuted: contact.isMuted,
      isFavorite: isFavorite ?? contact.isFavorite,
      isPinned: contact.isPinned,
      lastMessageDate: contact.lastMessageDate,
      unreadCount: unreadCount ?? contact.unreadCount,
      unreadMentionCount: contact.unreadMentionCount,
      ocvPreset: ocvPreset ?? contact.ocvPreset,
      customOCVArrayString: customOCVArrayString ?? contact.customOCVArrayString,
      avatarImageData: avatarImageData ?? contact.avatarImageData,
      isMyNode: isMyNode ?? contact.isMyNode,
      myNodeFirmwareVersion: contact.myNodeFirmwareVersion
    )
  }

  public func deleteContact(id: UUID) async throws {
    deletedContactIDs.append(id)
    if let error = stubbedDeleteContactError {
      throw error
    }
    let removedPublicKey = contacts[id]?.publicKey
    cascadeDeleteContactData(contactID: id)
    contacts.removeValue(forKey: id)
    if let removedPublicKey, !contacts.values.contains(where: { $0.publicKey == removedPublicKey }) {
      avatarsByPublicKey.removeValue(forKey: removedPublicKey)
    }
  }

  /// When true, the next `deleteContacts` suspends until `releaseDeleteContacts()`.
  private var deleteContactsHoldRequested = false
  private var deleteContactsHoldContinuation: CheckedContinuation<Void, Never>?
  public private(set) var deleteContactsCallCount = 0

  public func holdNextDeleteContacts() {
    deleteContactsHoldRequested = true
  }

  public func releaseDeleteContacts() {
    if let continuation = deleteContactsHoldContinuation {
      deleteContactsHoldContinuation = nil
      continuation.resume()
    }
    deleteContactsHoldRequested = false
  }

  public var isDeleteContactsHeld: Bool {
    deleteContactsHoldContinuation != nil
  }

  public func deleteContacts(
    radioID: UUID,
    publicKeys: Set<Data>,
    skippingPublicKeys: @Sendable () -> Set<Data>
  ) async throws -> [UUID] {
    deleteContactsCallCount += 1
    if deleteContactsHoldRequested {
      deleteContactsHoldRequested = false
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        deleteContactsHoldContinuation = continuation
      }
    }
    if let error = stubbedDeleteContactError {
      throw error
    }
    var ids: [UUID] = []
    for key in publicKeys {
      if skippingPublicKeys().contains(key) { continue }
      guard let contact = contacts.values.first(
        where: { $0.radioID == radioID && $0.publicKey == key }
      ) else { continue }
      if skippingPublicKeys().contains(key) { continue }
      try await deleteContact(id: contact.id)
      ids.append(contact.id)
    }
    return ids
  }

  public func deleteContactIfUnreferenced(id: UUID) async throws {
    // Same actor region as the message map: probe and delete with no suspension between.
    if messages.values.contains(where: { $0.contactID == id }) {
      return
    }
    try await deleteContact(id: id)
  }

  public func adoptOrphanedDirectMessages(
    radioID: UUID,
    contacts: [(id: UUID, publicKey: Data)]
  ) async throws -> [UUID: Int] {
    let candidates = contacts
    guard !candidates.isEmpty else { return [:] }
    var adoptedCounts: [UUID: Int] = [:]
    var newestDateByContact: [UUID: Date] = [:]
    var unreadByContact: [UUID: Int] = [:]
    var mentionByContact: [UUID: Int] = [:]

    for (id, message) in messages {
      guard message.radioID == radioID,
            message.contactID == nil,
            message.channelIndex == nil,
            message.direction == .incoming,
            let prefix = message.senderKeyPrefix,
            !prefix.isEmpty,
            !ReactionParser.isReactionText(message.text, isDM: true)
      else { continue }

      let matches = candidates.filter {
        $0.publicKey.count >= prefix.count && $0.publicKey.prefix(prefix.count) == prefix
      }
      guard matches.count == 1, let match = matches.first else { continue }

      var updated = message
      updated.contactID = match.id
      updated.deduplicationKey = DeduplicationKey.contentBased(
        contactID: match.id,
        channelIndex: nil,
        senderNodeName: message.senderNodeName,
        timestamp: message.timestamp,
        content: message.text
      )
      messages[id] = updated
      adoptedCounts[match.id, default: 0] += 1
      let messageDate = message.sortDate
      if let existing = newestDateByContact[match.id] {
        newestDateByContact[match.id] = max(existing, messageDate)
      } else {
        newestDateByContact[match.id] = messageDate
      }
      if !message.isRead {
        unreadByContact[match.id, default: 0] += 1
      }
      if message.containsSelfMention, !message.mentionSeen {
        mentionByContact[match.id, default: 0] += 1
      }
    }

    for (contactID, _) in adoptedCounts {
      guard let contact = self.contacts[contactID] else { continue }
      let newest = newestDateByContact[contactID]
      let lastMessageDate: Date? = if let newest, let existing = contact.lastMessageDate {
        max(existing, newest)
      } else {
        newest ?? contact.lastMessageDate
      }
      let unreadBump = contact.isBlocked ? 0 : (unreadByContact[contactID] ?? 0)
      let mentionBump = contact.isBlocked ? 0 : (mentionByContact[contactID] ?? 0)
      self.contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: lastMessageDate,
        unreadCount: contact.unreadCount + unreadBump,
        unreadMentionCount: contact.unreadMentionCount + mentionBump
      )
    }
    return adoptedCounts
  }

  /// Mirrors the real store's cascade: messages, their pending sends, and
  /// reactions scoped to the contact die together, keyed by the contact ID
  /// value rather than the contact row.
  private func cascadeDeleteContactData(contactID: UUID) {
    let messageIDs = Set(messages.values.filter { $0.contactID == contactID }.map(\.id))
    messages = messages.filter { !messageIDs.contains($0.key) }
    pendingSends = pendingSends.filter { !messageIDs.contains($0.value.messageID) }
    reactions = reactions.compactMapValues { list in
      let kept = list.filter { $0.contactID != contactID }
      return kept.isEmpty ? nil : kept
    }
  }

  public func updateContactLastMessage(contactID: UUID, date: Date?) async throws {
    if let error = stubbedUpdateContactLastMessageError { throw error }
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: date,
        unreadCount: contact.unreadCount,
        unreadMentionCount: contact.unreadMentionCount
      )
    }
  }

  public func incrementUnreadCount(contactID: UUID) async throws {
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: contact.lastMessageDate,
        unreadCount: contact.unreadCount + 1,
        unreadMentionCount: contact.unreadMentionCount
      )
    }
  }

  public func clearUnreadCount(contactID: UUID) async throws {
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: contact.lastMessageDate,
        unreadCount: 0,
        unreadMentionCount: contact.unreadMentionCount
      )
    }
  }

  // MARK: - Mention Tracking

  public func markMentionSeen(messageID: UUID) async throws {
    if let message = messages[messageID] {
      messages[messageID] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: message.status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts,
        deduplicationKey: message.deduplicationKey,
        linkPreviewURL: message.linkPreviewURL,
        linkPreviewTitle: message.linkPreviewTitle,
        linkPreviewImageData: message.linkPreviewImageData,
        linkPreviewIconData: message.linkPreviewIconData,
        linkPreviewFetched: message.linkPreviewFetched,
        containsSelfMention: message.containsSelfMention,
        mentionSeen: true
      )
    }
  }

  public func incrementUnreadMentionCount(contactID: UUID) async throws {
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: contact.lastMessageDate,
        unreadCount: contact.unreadCount,
        unreadMentionCount: contact.unreadMentionCount + 1
      )
    }
  }

  public func decrementUnreadMentionCount(contactID: UUID) async throws {
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: contact.lastMessageDate,
        unreadCount: contact.unreadCount,
        unreadMentionCount: max(0, contact.unreadMentionCount - 1)
      )
    }
  }

  public func clearUnreadMentionCount(contactID: UUID) async throws {
    if let contact = contacts[contactID] {
      contacts[contactID] = ContactDTO(
        id: contact.id,
        radioID: contact.radioID,
        publicKey: contact.publicKey,
        name: contact.name,
        typeRawValue: contact.typeRawValue,
        flags: contact.flags,
        outPathLength: contact.outPathLength,
        outPath: contact.outPath,
        lastAdvertTimestamp: contact.lastAdvertTimestamp,
        latitude: contact.latitude,
        longitude: contact.longitude,
        lastModified: contact.lastModified,
        lastHeardTimestamp: contact.lastHeardTimestamp,
        nickname: contact.nickname,
        isBlocked: contact.isBlocked,
        isMuted: contact.isMuted,
        isFavorite: contact.isFavorite,
        lastMessageDate: contact.lastMessageDate,
        unreadCount: contact.unreadCount,
        unreadMentionCount: 0
      )
    }
  }

  public func incrementChannelUnreadMentionCount(channelID: UUID) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: channel.unreadCount,
        unreadMentionCount: channel.unreadMentionCount + 1,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func decrementChannelUnreadMentionCount(channelID: UUID) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: channel.unreadCount,
        unreadMentionCount: max(0, channel.unreadMentionCount - 1),
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func clearChannelUnreadMentionCount(channelID: UUID) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: channel.unreadCount,
        unreadMentionCount: 0,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func fetchUnseenMentionIDs(contactID: UUID) async throws -> [UUID] {
    messages.values
      .filter { $0.contactID == contactID && $0.containsSelfMention && !$0.mentionSeen }
      .sorted { $0.timestamp < $1.timestamp }
      .map(\.id)
  }

  public func fetchUnseenChannelMentionIDs(radioID: UUID, channelIndex: UInt8) async throws -> [UUID] {
    messages.values
      .filter { $0.radioID == radioID && $0.channelIndex == channelIndex && $0.containsSelfMention && !$0.mentionSeen }
      .sorted { $0.timestamp < $1.timestamp }
      .map(\.id)
  }

  public func deleteMessagesForContact(contactID: UUID) async throws {
    deletedMessagesForContactIDs.append(contactID)
    cascadeDeleteContactData(contactID: contactID)
  }

  public func fetchBlockedContacts(radioID: UUID) async throws -> [ContactDTO] {
    if let error = stubbedFetchContactError {
      throw error
    }
    return Array(contacts.values.filter { $0.radioID == radioID && $0.isBlocked })
  }

  // MARK: - Blocked Channel Senders

  public var blockedChannelSenders: [String: BlockedChannelSenderDTO] = [:]
  public private(set) var savedBlockedChannelSenders: [BlockedChannelSenderDTO] = []
  public private(set) var deletedBlockedChannelSenderNames: [(radioID: UUID, name: String)] = []

  public func saveBlockedChannelSender(_ dto: BlockedChannelSenderDTO) async throws {
    savedBlockedChannelSenders.append(dto)
    blockedChannelSenders["\(dto.radioID)-\(dto.name)"] = dto
  }

  public func deleteBlockedChannelSender(radioID: UUID, name: String) async throws {
    deletedBlockedChannelSenderNames.append((radioID: radioID, name: name))
    blockedChannelSenders.removeValue(forKey: "\(radioID)-\(name)")
  }

  public func fetchBlockedChannelSenders(radioID: UUID) async throws -> [BlockedChannelSenderDTO] {
    Array(blockedChannelSenders.values.filter { $0.radioID == radioID })
  }

  // MARK: - Channel Operations

  private var fetchChannelsHold: (@Sendable () async -> Void)?

  public func setFetchChannelsHold(_ hold: (@Sendable () async -> Void)?) {
    fetchChannelsHold = hold
  }

  public func fetchChannels(radioID: UUID) async throws -> [ChannelDTO] {
    if let error = stubbedFetchChannelError {
      throw error
    }
    let snapshot = channels.values.filter { $0.radioID == radioID }.sorted { $0.index < $1.index }
    await fetchChannelsHold?()
    return snapshot
  }

  public func fetchChannel(radioID: UUID, index: UInt8) async throws -> ChannelDTO? {
    if let error = stubbedFetchChannelError {
      throw error
    }
    return channels.values.first { $0.radioID == radioID && $0.index == index }
  }

  public func fetchChannel(id: UUID) async throws -> ChannelDTO? {
    if let error = stubbedFetchChannelError {
      throw error
    }
    return channels[id]
  }

  @discardableResult
  public func saveChannel(radioID: UUID, from info: ChannelInfo) async throws -> UUID {
    if let error = stubbedSaveChannelError {
      throw error
    }
    // Check if channel already exists
    if let existing = channels.values.first(where: { $0.radioID == radioID && $0.index == info.index }) {
      // Update existing
      channels[existing.id] = ChannelDTO(
        id: existing.id,
        radioID: radioID,
        index: info.index,
        name: info.name,
        secret: info.secret,
        isEnabled: !info.name.isEmpty,
        lastMessageDate: existing.lastMessageDate,
        unreadCount: existing.unreadCount,
        unreadMentionCount: existing.unreadMentionCount,
        notificationLevel: existing.notificationLevel,
        isPinned: existing.isPinned
      )
      return existing.id
    }
    let id = UUID()
    let dto = ChannelDTO(
      id: id,
      radioID: radioID,
      index: info.index,
      name: info.name,
      secret: info.secret,
      isEnabled: !info.name.isEmpty,
      lastMessageDate: nil,
      unreadCount: 0,
      unreadMentionCount: 0,
      notificationLevel: .all,
      isPinned: false
    )
    channels[id] = dto
    savedChannels.append(dto)
    return id
  }

  public func saveChannel(_ dto: ChannelDTO) async throws {
    savedChannels.append(dto)
    if let error = stubbedSaveChannelError {
      throw error
    }
    channels[dto.id] = dto
  }

  public func deleteChannel(id: UUID) async throws {
    deletedChannelIDs.append(id)
    if let error = stubbedDeleteChannelError {
      throw error
    }
    channels.removeValue(forKey: id)
  }

  public func deleteMessagesForChannel(radioID: UUID, channelIndex: UInt8) async throws {
    deletedMessagesForChannelCalls.append((radioID: radioID, channelIndex: channelIndex))
    messages = messages.filter { $0.value.radioID != radioID || $0.value.channelIndex != channelIndex }
  }

  public func deleteChannelMessages(fromSender senderName: String, radioID: UUID) async throws {
    deletedChannelMessagesFromSenderCalls.append((senderName: senderName, radioID: radioID))
    messages = messages.filter { _, msg in
      !(msg.senderNodeName == senderName && msg.radioID == radioID && msg.channelIndex != nil)
    }
  }

  public func updateChannelLastMessage(channelID: UUID, date: Date?) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: date,
        unreadCount: channel.unreadCount,
        unreadMentionCount: channel.unreadMentionCount,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func incrementChannelUnreadCount(channelID: UUID) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: channel.unreadCount + 1,
        unreadMentionCount: channel.unreadMentionCount,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func clearChannelUnreadCount(radioID: UUID, index: UInt8) async throws {
    if let channel = channels.values.first(where: { $0.radioID == radioID && $0.index == index }) {
      channels[channel.id] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: 0,
        unreadMentionCount: 0,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func clearChannelUnreadCount(channelID: UUID) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: 0,
        unreadMentionCount: channel.unreadMentionCount,
        notificationLevel: channel.notificationLevel,
        isPinned: channel.isPinned
      )
    }
  }

  public func setChannelNotificationLevel(_ channelID: UUID, level: NotificationLevel) async throws {
    if let channel = channels[channelID] {
      channels[channelID] = ChannelDTO(
        id: channel.id,
        radioID: channel.radioID,
        index: channel.index,
        name: channel.name,
        secret: channel.secret,
        isEnabled: channel.isEnabled,
        lastMessageDate: channel.lastMessageDate,
        unreadCount: channel.unreadCount,
        unreadMentionCount: channel.unreadMentionCount,
        notificationLevel: level,
        isPinned: channel.isPinned
      )
    }
  }

  public func setSessionNotificationLevel(_ sessionID: UUID, level: NotificationLevel) async throws {
    // Stub - sessions not tracked in mock
  }

  // MARK: - RxLogEntry Lookup

  private var mockRxLogEntries: [RxLogEntryDTO] = []

  public func setMockRxLogEntry(_ entry: RxLogEntryDTO) {
    mockRxLogEntries.append(entry)
  }

  public func findRxLogEntry(
    radioID: UUID,
    channelIndex: UInt8?,
    senderTimestamp: UInt32
  ) throws -> RxLogEntryDTO? {
    if let channelIndex {
      mockRxLogEntries.first { entry in
        entry.radioID == radioID &&
          entry.channelIndex == channelIndex &&
          entry.senderTimestamp == senderTimestamp
      }
    } else {
      mockRxLogEntries.first { entry in
        entry.radioID == radioID &&
          entry.senderTimestamp == senderTimestamp &&
          entry.channelIndex == nil
      }
    }
  }

  public func fetchRxLogEntries(
    radioID: UUID,
    channelIndex: UInt8,
    senderTimestamp: UInt32
  ) throws -> [RxLogEntryDTO] {
    mockRxLogEntries
      .filter { entry in
        entry.radioID == radioID &&
          entry.channelIndex == channelIndex &&
          entry.senderTimestamp == senderTimestamp
      }
      .sorted { $0.receivedAt < $1.receivedAt }
  }

  public func findRxLogEntryBySenderPrefix(
    radioID: UUID,
    senderPrefixByte: UInt8,
    receivedSince: Date
  ) throws -> RxLogEntryDTO? {
    mockRxLogEntries.first { entry in
      entry.radioID == radioID &&
        entry.channelIndex == nil &&
        entry.payloadType == .textMessage &&
        entry.receivedAt >= receivedSince &&
        entry.packetPayload.count >= 2 &&
        entry.packetPayload[1] == senderPrefixByte
    }
  }

  // MARK: - RX Log

  public private(set) var updatedRxLogRegions: [(id: UUID, regionScope: String?, regionScopeMatches: [String])] = []
  public private(set) var updatedChannelMessageRegions: [(channelIndex: UInt8, senderTimestamp: UInt32, regionScope: String?, regionScopeMatches: [String])] = []
  public private(set) var updatedDMMessageRegions: [(senderPrefixByte: UInt8, senderTimestamp: UInt32, regionScope: String?, regionScopeMatches: [String])] = []

  public func saveRxLogEntry(_ dto: RxLogEntryDTO) async throws {
    mockRxLogEntries.append(dto)
  }

  public func fetchRxLogEntries(radioID: UUID, limit: Int) async throws -> [RxLogEntryDTO] {
    Array(
      mockRxLogEntries
        .filter { $0.radioID == radioID }
        .sorted { $0.receivedAt > $1.receivedAt }
        .prefix(limit)
    )
  }

  public func clearRxLogEntries(radioID: UUID) async throws {
    mockRxLogEntries.removeAll { $0.radioID == radioID }
  }

  public func pruneRxLogEntries(radioID: UUID, keepCount: Int, pruneThreshold: Int) async throws {
    let entries = mockRxLogEntries.filter { $0.radioID == radioID }
    guard entries.count > keepCount + pruneThreshold else { return }
    let keptIDs = Set(entries.sorted { $0.receivedAt > $1.receivedAt }.prefix(keepCount).map(\.id))
    mockRxLogEntries.removeAll { $0.radioID == radioID && !keptIDs.contains($0.id) }
  }

  public func fetchEntriesWithTransportCode(radioID: UUID, limit: Int) async throws -> [RxLogEntryDTO] {
    Array(
      mockRxLogEntries
        .filter { $0.radioID == radioID && $0.transportCode != nil }
        .sorted { $0.receivedAt > $1.receivedAt }
        .prefix(limit)
    )
  }

  public func fetchRecentEntriesByDecryptStatus(radioID: UUID, status: DecryptStatus, since: Date) async throws -> [RxLogEntryDTO] {
    mockRxLogEntries.filter { $0.radioID == radioID && $0.decryptStatus == status && $0.receivedAt >= since }
  }

  public func batchUpdateRxLogRegion(
    updates: [(id: UUID, regionScope: String?, regionScopeMatches: [String])]
  ) async throws {
    updatedRxLogRegions.append(contentsOf: updates)
  }

  public func batchUpdateRxLogDecryption(
    _ updates: [(id: UUID, channelIndex: UInt8?, channelName: String?, senderTimestamp: UInt32?)]
  ) async throws {
    for update in updates {
      guard let index = mockRxLogEntries.firstIndex(where: { $0.id == update.id }) else { continue }
      mockRxLogEntries[index].channelIndex = update.channelIndex
      mockRxLogEntries[index].channelName = update.channelName
      mockRxLogEntries[index].senderTimestamp = update.senderTimestamp
    }
  }

  @discardableResult
  public func batchUpdateChannelMessageRegion(
    radioID: UUID,
    updates: [(channelIndex: UInt8, senderTimestamp: UInt32, regionScope: String?, regionScopeMatches: [String])]
  ) async throws -> [UUID] {
    updatedChannelMessageRegions.append(contentsOf: updates)
    return []
  }

  @discardableResult
  public func batchUpdateDMMessageRegion(
    radioID: UUID,
    updates: [(senderPrefixByte: UInt8, senderTimestamp: UInt32, regionScope: String?, regionScopeMatches: [String])]
  ) async throws -> [UUID] {
    updatedDMMessageRegions.append(contentsOf: updates)
    return []
  }

  // MARK: - Saved Trace Paths

  public var savedTracePaths: [UUID: SavedTracePathDTO] = [:]

  public func fetchSavedTracePaths(radioID: UUID) async throws -> [SavedTracePathDTO] {
    savedTracePaths.values.filter { $0.radioID == radioID }.sorted(by: { $0.createdDate > $1.createdDate })
  }

  public func fetchSavedTracePath(id: UUID) async throws -> SavedTracePathDTO? {
    savedTracePaths[id]
  }

  public func createSavedTracePath(radioID: UUID, name: String, pathBytes: Data, hashSize: Int, initialRun: TracePathRunDTO?) async throws -> SavedTracePathDTO {
    let id = UUID()
    let runs = initialRun.map { [$0] } ?? []
    let dto = SavedTracePathDTO(
      id: id,
      radioID: radioID,
      name: name,
      pathBytes: pathBytes,
      hashSize: hashSize,
      createdDate: Date(),
      runs: runs
    )
    savedTracePaths[id] = dto
    return dto
  }

  public func updateSavedTracePathName(id: UUID, name: String) async throws {
    if let path = savedTracePaths[id] {
      savedTracePaths[id] = SavedTracePathDTO(
        id: path.id,
        radioID: path.radioID,
        name: name,
        pathBytes: path.pathBytes,
        hashSize: path.hashSize,
        createdDate: path.createdDate,
        runs: path.runs
      )
    }
  }

  public func deleteSavedTracePath(id: UUID) async throws {
    savedTracePaths.removeValue(forKey: id)
  }

  public func appendTracePathRun(pathID: UUID, run: TracePathRunDTO) async throws {
    if let path = savedTracePaths[pathID] {
      var runs = path.runs
      runs.append(run)
      savedTracePaths[pathID] = SavedTracePathDTO(
        id: path.id,
        radioID: path.radioID,
        name: path.name,
        pathBytes: path.pathBytes,
        hashSize: path.hashSize,
        createdDate: path.createdDate,
        runs: runs
      )
    }
  }

  // MARK: - Heard Repeats

  public func findSentChannelMessage(radioID: UUID, channelIndex: UInt8, timestamp: UInt32, text: String) async throws -> MessageDTO? {
    nil // Stub
  }

  public func saveMessageRepeat(_ dto: MessageRepeatDTO) async throws {
    // Stub - no-op
  }

  public func fetchMessageRepeats(messageID: UUID) async throws -> [MessageRepeatDTO] {
    [] // Stub
  }

  public func incrementMessageHeardRepeats(id: UUID) async throws -> Int {
    0 // Stub
  }

  public func admitIncomingPath(
    messageID: UUID,
    pathNodes: Data,
    pathLength: UInt8,
    snr: Double?,
    rssi: Int?,
    receivedAt: Date,
    rxLogEntryID: UUID?,
    canonicalContext: IncomingCanonicalContext?
  ) async throws -> IncomingPathAdmission {
    guard var message = messages[messageID] else { return .missingParent }
    if message.pathNodes == nil {
      message.pathNodes = pathNodes
      message.pathLength = pathLength
      if message.rssi == nil {
        message.rssi = rssi
      }
      if let canonicalContext {
        if message.routeType == nil, let routeType = canonicalContext.routeType {
          message.routeType = routeType
        }
        if message.regionScope == nil, message.regionScopeMatches.isEmpty,
           canonicalContext.regionScope != nil || !canonicalContext.regionScopeMatches.isEmpty {
          message.regionScope = canonicalContext.regionScope
          message.regionScopeMatches = canonicalContext.regionScopeMatches
        }
      }
      messages[messageID] = message
      return .adoptedCanonical
    }
    if message.pathNodes == pathNodes {
      if message.rssi == nil, let rssi {
        message.rssi = rssi
        messages[messageID] = message
      }
      return .unchanged
    }
    if let rxLogEntryID, repeatRows.contains(where: { $0.rxLogEntryID == rxLogEntryID }) {
      return .unchanged
    }
    if repeatRows.contains(where: { $0.messageID == messageID && $0.pathNodes == pathNodes }) {
      return .unchanged
    }
    repeatRows.append(MessageRepeatDTO(
      messageID: messageID,
      receivedAt: receivedAt,
      pathNodes: pathNodes,
      pathLength: pathLength,
      snr: snr,
      rssi: rssi,
      rxLogEntryID: rxLogEntryID
    ))
    message.heardRepeats += 1
    messages[messageID] = message
    return .recordedExtra(message.heardRepeats)
  }

  public func admitSentEcho(
    messageID: UUID,
    expectedTimestamp: UInt32,
    receivedAt: Date,
    pathNodes: Data,
    pathLength: UInt8,
    snr: Double?,
    rssi: Int?,
    rxLogEntryID: UUID?
  ) async throws -> Int? {
    guard var message = messages[messageID] else { throw PersistenceStoreError.messageNotFound }
    guard message.timestamp == expectedTimestamp else { return nil }
    if let rxLogEntryID, repeatRows.contains(where: { $0.rxLogEntryID == rxLogEntryID }) {
      return nil
    }
    repeatRows.append(MessageRepeatDTO(
      messageID: messageID,
      receivedAt: receivedAt,
      pathNodes: pathNodes,
      pathLength: pathLength,
      snr: snr,
      rssi: rssi,
      rxLogEntryID: rxLogEntryID
    ))
    message.heardRepeats += 1
    messages[messageID] = message
    return message.heardRepeats
  }

  private var repeatRows: [MessageRepeatDTO] = []

  public func adoptIncomingPathIfUnknown(id: UUID, pathNodes: Data, pathLength: UInt8) async throws -> Bool {
    guard var message = messages[id] else { return false }
    if message.pathNodes != nil { return false }
    message.pathNodes = pathNodes
    message.pathLength = pathLength
    messages[id] = message
    return true
  }

  public func incrementMessageSendCount(id: UUID) async throws -> Int {
    if let message = messages[id] {
      let newCount = message.sendCount + 1
      messages[id] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: message.status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        sendCount: newCount,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts
      )
      return newCount
    }
    return 0
  }

  // MARK: - Debug Log Operations

  public func saveDebugLogEntries(_ entries: [DebugLogEntryDTO]) async throws {
    if let error = stubbedDebugLogError {
      throw error
    }
    debugLogEntries.append(contentsOf: entries)
  }

  public func fetchDebugLogEntries(since: Date, limit: Int) async throws -> [DebugLogEntryDTO] {
    if let error = stubbedDebugLogError {
      throw error
    }
    return debugLogEntries
      .filter { $0.timestamp >= since }
      .sorted { $0.timestamp < $1.timestamp }
      .prefix(limit)
      .map(\.self)
  }

  public func countDebugLogEntries() async throws -> Int {
    if let error = stubbedDebugLogError {
      throw error
    }
    return debugLogEntries.count
  }

  public func pruneDebugLogEntries(olderThan cutoff: Date, keepCount: Int) async throws {
    if let error = stubbedDebugLogError {
      throw error
    }
    debugLogEntries.removeAll { $0.timestamp < cutoff }
    let sorted = debugLogEntries.sorted { $0.timestamp > $1.timestamp }
    let toKeep = Set(sorted.prefix(keepCount).map(\.id))
    debugLogEntries.removeAll { !toKeep.contains($0.id) }
  }

  public func clearDebugLogEntries() async throws {
    if let error = stubbedDebugLogError {
      throw error
    }
    debugLogEntries.removeAll()
  }

  // MARK: - Link Preview Cache

  public var linkPreviews: [String: LinkPreviewDataDTO] = [:]

  public func fetchLinkPreview(url: String) async throws -> LinkPreviewDataDTO? {
    linkPreviews[url]
  }

  public func saveLinkPreview(_ dto: LinkPreviewDataDTO) async throws {
    linkPreviews[dto.url] = dto
  }

  // MARK: - Device Operations

  /// Devices keyed by radio ID
  public var devices: [UUID: DeviceDTO] = [:]
  public private(set) var updatedLastContactSyncs: [(radioID: UUID, timestamp: UInt32)] = []

  public func fetchDevice(id: UUID) async throws -> DeviceDTO? {
    devices.values.first { $0.id == id }
  }

  public func fetchDevice(radioID: UUID) async throws -> DeviceDTO? {
    devices[radioID]
  }

  public func updateDeviceLastContactSync(radioID: UUID, timestamp: UInt32) async throws {
    updatedLastContactSyncs.append((radioID: radioID, timestamp: timestamp))
    if var device = devices[radioID] {
      device.lastContactSync = timestamp
      devices[radioID] = device
    }
  }

  public func saveDevice(_ dto: DeviceDTO) async throws {
    devices[dto.radioID] = dto
  }

  public func updateDeviceOCVSettings(id: UUID, preset: String, customArray: String?) async throws -> DeviceDTO? {
    guard let current = devices.values.first(where: { $0.id == id }) else { return nil }
    let updated = current.copy {
      $0.ocvPreset = preset
      $0.customOCVArrayString = customArray
    }
    devices[updated.radioID] = updated
    return updated
  }

  // MARK: - Room Session State

  public var remoteNodeSessions: [UUID: RemoteNodeSessionDTO] = [:]
  public private(set) var markedDisconnectedSessionIDs: [UUID] = []
  public private(set) var markedConnectedSessionIDs: [UUID] = []
  public private(set) var updatedRoomActivitySessionIDs: [UUID] = []
  public private(set) var savedRemoteNodeSessions: [RemoteNodeSessionDTO] = []
  public private(set) var updatedSessionConnections: [(id: UUID, isConnected: Bool, permissionLevel: RoomPermissionLevel)] = []
  public private(set) var deletedRemoteNodeSessionIDs: [UUID] = []
  private var updateRemoteNodeSessionConnectionHold: (@Sendable () async -> Void)?

  public func setUpdateRemoteNodeSessionConnectionHold(_ hold: (@Sendable () async -> Void)?) {
    updateRemoteNodeSessionConnectionHold = hold
  }

  public func fetchRemoteNodeSession(id: UUID) async throws -> RemoteNodeSessionDTO? {
    remoteNodeSessions[id]
  }

  public func fetchRemoteNodeSession(publicKey: Data) async throws -> RemoteNodeSessionDTO? {
    remoteNodeSessions.values.first { $0.publicKey == publicKey }
  }

  public func fetchRemoteNodeSessionByPrefix(_ prefix: Data) async throws -> RemoteNodeSessionDTO? {
    remoteNodeSessions.values.first { $0.publicKey.prefix(6) == prefix }
  }

  public func fetchRemoteNodeSession(radioID: UUID, publicKeyPrefix prefix: Data) async throws -> RemoteNodeSessionDTO? {
    remoteNodeSessions.values.first { $0.radioID == radioID && $0.publicKey.prefix(6) == prefix }
  }

  public func disconnectAllRemoteNodeSessions(radioID: UUID) async throws {
    for (id, session) in remoteNodeSessions where session.radioID == radioID && session.isConnected {
      remoteNodeSessions[id] = RemoteNodeSessionDTO(
        id: session.id,
        radioID: session.radioID,
        publicKey: session.publicKey,
        name: session.name,
        role: session.role,
        latitude: session.latitude,
        longitude: session.longitude,
        isConnected: false,
        permissionLevel: session.permissionLevel,
        lastConnectedDate: session.lastConnectedDate,
        lastBatteryMillivolts: session.lastBatteryMillivolts,
        lastUptimeSeconds: session.lastUptimeSeconds,
        lastNoiseFloor: session.lastNoiseFloor,
        unreadCount: session.unreadCount,
        notificationLevel: session.notificationLevel,
        isPinned: session.isPinned,
        lastRxAirtimeSeconds: session.lastRxAirtimeSeconds,
        neighborCount: session.neighborCount,
        lastSyncTimestamp: session.lastSyncTimestamp,
        lastMessageDate: session.lastMessageDate
      )
    }
  }

  public func fetchRemoteNodeSessions(radioID: UUID) async throws -> [RemoteNodeSessionDTO] {
    remoteNodeSessions.values.filter { $0.radioID == radioID }
  }

  public func fetchConnectedRemoteNodeSessions() async throws -> [RemoteNodeSessionDTO] {
    remoteNodeSessions.values.filter(\.isConnected)
  }

  public func saveRemoteNodeSessionDTO(_ dto: RemoteNodeSessionDTO) async throws {
    savedRemoteNodeSessions.append(dto)
    remoteNodeSessions[dto.id] = dto
  }

  public func reuseOrCreateRemoteNodeSession(
    _ presentation: RoomSessionPresentation
  ) async throws -> RemoteNodeSessionDTO {
    let matches = remoteNodeSessions.values
      .filter { $0.radioID == presentation.radioID && $0.publicKey == presentation.publicKey }
      .sorted { $0.name < $1.name }
    if let existing = matches.first {
      let updated = RemoteNodeSessionDTO(
        id: existing.id,
        radioID: existing.radioID,
        publicKey: presentation.publicKey,
        name: presentation.name,
        role: presentation.role,
        latitude: presentation.latitude,
        longitude: presentation.longitude,
        isConnected: false,
        permissionLevel: existing.permissionLevel,
        lastConnectedDate: existing.lastConnectedDate,
        lastBatteryMillivolts: existing.lastBatteryMillivolts,
        lastUptimeSeconds: existing.lastUptimeSeconds,
        lastNoiseFloor: existing.lastNoiseFloor,
        unreadCount: existing.unreadCount,
        notificationLevel: existing.notificationLevel,
        isPinned: existing.isPinned,
        lastRxAirtimeSeconds: existing.lastRxAirtimeSeconds,
        neighborCount: existing.neighborCount,
        lastSyncTimestamp: existing.lastSyncTimestamp,
        lastMessageDate: existing.lastMessageDate
      )
      remoteNodeSessions[existing.id] = updated
      for duplicate in matches.dropFirst() {
        remoteNodeSessions.removeValue(forKey: duplicate.id)
      }
      return updated
    }
    let created = RemoteNodeSessionDTO(
      radioID: presentation.radioID,
      publicKey: presentation.publicKey,
      name: presentation.name,
      role: presentation.role,
      latitude: presentation.latitude,
      longitude: presentation.longitude,
      isConnected: false
    )
    remoteNodeSessions[created.id] = created
    return created
  }

  public func updateRemoteNodeSessionConnection(id: UUID, isConnected: Bool, permissionLevel: RoomPermissionLevel) async throws {
    updatedSessionConnections.append((id: id, isConnected: isConnected, permissionLevel: permissionLevel))
    await updateRemoteNodeSessionConnectionHold?()
    if let session = remoteNodeSessions[id] {
      remoteNodeSessions[id] = RemoteNodeSessionDTO(
        id: session.id,
        radioID: session.radioID,
        publicKey: session.publicKey,
        name: session.name,
        role: session.role,
        latitude: session.latitude,
        longitude: session.longitude,
        isConnected: isConnected,
        permissionLevel: permissionLevel,
        lastConnectedDate: session.lastConnectedDate,
        lastBatteryMillivolts: session.lastBatteryMillivolts,
        lastUptimeSeconds: session.lastUptimeSeconds,
        lastNoiseFloor: session.lastNoiseFloor,
        unreadCount: session.unreadCount,
        notificationLevel: session.notificationLevel,
        lastRxAirtimeSeconds: session.lastRxAirtimeSeconds,
        neighborCount: session.neighborCount,
        lastSyncTimestamp: session.lastSyncTimestamp,
        lastMessageDate: session.lastMessageDate
      )
    }
  }

  public func cleanupDuplicateRemoteNodeSessions(publicKey: Data, keepID: UUID) async throws {
    guard let kept = remoteNodeSessions[keepID] else { return }
    let duplicateIDs = remoteNodeSessions.values
      .filter { $0.publicKey == publicKey && $0.id != keepID && $0.radioID == kept.radioID }
      .map(\.id)
    for id in duplicateIDs {
      remoteNodeSessions.removeValue(forKey: id)
    }
  }

  public func deleteRemoteNodeSession(id: UUID) async throws {
    deletedRemoteNodeSessionIDs.append(id)
    remoteNodeSessions.removeValue(forKey: id)
    roomMessages = roomMessages.filter { $0.value.sessionID != id }
  }

  public func markSessionDisconnected(_ sessionID: UUID) throws {
    markedDisconnectedSessionIDs.append(sessionID)
  }

  @discardableResult
  public func markRoomSessionConnected(_ sessionID: UUID) throws -> Bool {
    markedConnectedSessionIDs.append(sessionID)
    return true
  }

  public func updateRoomActivity(_ sessionID: UUID, syncTimestamp: UInt32?) throws {
    updatedRoomActivitySessionIDs.append(sessionID)
  }

  // MARK: - Room Message Operations

  public var roomMessages: [UUID: RoomMessageDTO] = [:]
  public private(set) var savedRoomMessages: [RoomMessageDTO] = []
  public private(set) var updatedRoomMessageStatuses: [(id: UUID, status: MessageStatus, ackCode: UInt32?, roundTripTime: UInt32?)] = []

  public func saveRoomMessage(_ dto: RoomMessageDTO) async throws {
    savedRoomMessages.append(dto)
    roomMessages[dto.id] = dto
  }

  public func fetchRoomMessage(id: UUID) async throws -> RoomMessageDTO? {
    roomMessages[id]
  }

  public func fetchRoomMessages(sessionID: UUID, limit: Int?, offset: Int?) async throws -> [RoomMessageDTO] {
    let filtered = roomMessages.values.filter { $0.sessionID == sessionID }
      .sorted { $0.timestamp < $1.timestamp }
    var result = Array(filtered)
    if let offset {
      result = Array(result.dropFirst(offset))
    }
    if let limit {
      result = Array(result.prefix(limit))
    }
    return result
  }

  public func isDuplicateRoomMessage(sessionID: UUID, deduplicationKey: String) async throws -> Bool {
    roomMessages.values.contains { $0.sessionID == sessionID && $0.deduplicationKey == deduplicationKey }
  }

  public func updateRoomMessageStatus(
    id: UUID,
    status: MessageStatus,
    ackCode: UInt32?,
    roundTripTime: UInt32?
  ) async throws {
    updatedRoomMessageStatuses.append((id: id, status: status, ackCode: ackCode, roundTripTime: roundTripTime))
    if let message = roomMessages[id] {
      roomMessages[id] = RoomMessageDTO(
        id: message.id,
        sessionID: message.sessionID,
        authorKeyPrefix: message.authorKeyPrefix,
        authorName: message.authorName,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        isFromSelf: message.isFromSelf,
        status: status,
        ackCode: ackCode ?? message.ackCode,
        roundTripTime: roundTripTime ?? message.roundTripTime,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts
      )
    }
  }

  public func updateRoomMessageRetryStatus(
    id: UUID,
    status: MessageStatus,
    retryAttempt: Int,
    maxRetryAttempts: Int
  ) async throws {
    if let message = roomMessages[id] {
      roomMessages[id] = RoomMessageDTO(
        id: message.id,
        sessionID: message.sessionID,
        authorKeyPrefix: message.authorKeyPrefix,
        authorName: message.authorName,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        isFromSelf: message.isFromSelf,
        status: status,
        ackCode: message.ackCode,
        roundTripTime: message.roundTripTime,
        retryAttempt: retryAttempt,
        maxRetryAttempts: maxRetryAttempts
      )
    }
  }

  public private(set) var incrementedRoomUnreadSessionIDs: [UUID] = []
  public private(set) var resetRoomUnreadSessionIDs: [UUID] = []

  public func incrementRoomUnreadCount(_ sessionID: UUID) async throws {
    incrementedRoomUnreadSessionIDs.append(sessionID)
  }

  public func resetRoomUnreadCount(_ sessionID: UUID) async throws {
    resetRoomUnreadSessionIDs.append(sessionID)
  }

  // MARK: - Discovered Nodes

  public var discoveredNodes: [UUID: DiscoveredNodeDTO] = [:]

  public func upsertDiscoveredNode(
    radioID: UUID,
    from frame: ContactFrame,
    receivedAt: Date = Date()
  ) async throws -> (node: DiscoveredNodeDTO, isNew: Bool) {
    if let existing = discoveredNodes.values.first(where: { $0.radioID == radioID && $0.publicKey == frame.publicKey }) {
      guard receivedAt >= existing.lastHeard else {
        return (node: existing, isNew: false)
      }
      let updated = DiscoveredNodeDTO(
        id: existing.id,
        radioID: radioID,
        publicKey: frame.publicKey,
        name: frame.name,
        typeRawValue: frame.type.rawValue,
        lastHeard: receivedAt,
        lastAdvertTimestamp: frame.lastAdvertTimestamp,
        latitude: frame.latitude,
        longitude: frame.longitude,
        outPathLength: frame.outPathLength,
        outPath: frame.outPath,
        inboundHopCount: existing.inboundHopCount,
        inboundHopAdvertTimestamp: existing.inboundHopAdvertTimestamp
      )
      discoveredNodes[existing.id] = updated
      return (node: updated, isNew: false)
    }

    let id = UUID()
    let dto = DiscoveredNodeDTO(
      id: id,
      radioID: radioID,
      publicKey: frame.publicKey,
      name: frame.name,
      typeRawValue: frame.type.rawValue,
      lastHeard: receivedAt,
      lastAdvertTimestamp: frame.lastAdvertTimestamp,
      latitude: frame.latitude,
      longitude: frame.longitude,
      outPathLength: frame.outPathLength,
      outPath: frame.outPath,
      inboundHopCount: nil,
      inboundHopAdvertTimestamp: nil
    )
    discoveredNodes[id] = dto
    return (node: dto, isNew: true)
  }

  public private(set) var batchUpsertCallCount = 0
  private var onBatchUpsertDiscoveredNodes: (@Sendable () async -> Void)?

  public func setOnBatchUpsertDiscoveredNodes(_ hook: (@Sendable () async -> Void)?) {
    onBatchUpsertDiscoveredNodes = hook
  }

  public func batchUpsertDiscoveredNodes(
    radioID: UUID,
    entries: [(frame: ContactFrame, receivedAt: Date)]
  ) async throws -> [(node: DiscoveredNodeDTO, isNew: Bool)] {
    batchUpsertCallCount += 1
    if let onBatchUpsertDiscoveredNodes {
      await onBatchUpsertDiscoveredNodes()
    }
    var results: [(node: DiscoveredNodeDTO, isNew: Bool)] = []
    results.reserveCapacity(entries.count)
    for entry in entries {
      try await results.append(upsertDiscoveredNode(
        radioID: radioID,
        from: entry.frame,
        receivedAt: entry.receivedAt
      ))
    }
    return results
  }

  /// Records every `setInboundHopCount` call for assertion and applies the same adopt rule as the
  /// production store so tests can observe the resulting stored value via `discoveredNodes`.
  public private(set) var inboundHopCountCalls: [(radioID: UUID, publicKey: Data, hopCount: Int, advertTimestamp: UInt32?)] = []

  public func setInboundHopCount(radioID: UUID, publicKey: Data, hopCount: Int, advertTimestamp: UInt32?) async throws {
    inboundHopCountCalls.append((radioID: radioID, publicKey: publicKey, hopCount: hopCount, advertTimestamp: advertTimestamp))
    guard let existing = discoveredNodes.values.first(where: {
      $0.radioID == radioID && $0.publicKey == publicKey
    }), let adopted = adoptInboundHop(
      storedHops: existing.inboundHopCount,
      storedTimestamp: existing.inboundHopAdvertTimestamp,
      incomingHops: hopCount,
      incomingTimestamp: advertTimestamp
    ) else { return }
    discoveredNodes[existing.id] = DiscoveredNodeDTO(
      id: existing.id,
      radioID: existing.radioID,
      publicKey: existing.publicKey,
      name: existing.name,
      typeRawValue: existing.typeRawValue,
      lastHeard: existing.lastHeard,
      lastAdvertTimestamp: existing.lastAdvertTimestamp,
      latitude: existing.latitude,
      longitude: existing.longitude,
      outPathLength: existing.outPathLength,
      outPath: existing.outPath,
      inboundHopCount: adopted.hopCount,
      inboundHopAdvertTimestamp: adopted.advertTimestamp
    )
  }

  public func fetchDiscoveredNodes(radioID: UUID) async throws -> [DiscoveredNodeDTO] {
    discoveredNodes.values.filter { $0.radioID == radioID }
  }

  public func deleteDiscoveredNode(id: UUID) async throws {
    discoveredNodes.removeValue(forKey: id)
  }

  public func clearDiscoveredNodes(radioID: UUID) async throws {
    let keysToRemove = discoveredNodes.values
      .filter { $0.radioID == radioID }
      .map(\.id)
    for key in keysToRemove {
      discoveredNodes.removeValue(forKey: key)
    }
  }

  public func setStubbedFetchContactPublicKeysError(_ error: Error?) {
    stubbedFetchContactPublicKeysError = error
  }

  public func fetchContactPublicKeys(radioID: UUID) async throws -> Set<Data> {
    if let error = stubbedFetchContactPublicKeysError {
      throw error
    }
    if let error = stubbedFetchContactError {
      throw error
    }
    return Set(contacts.values.filter { $0.radioID == radioID }.map(\.publicKey))
  }

  // MARK: - Reactions

  public var reactions: [UUID: [ReactionDTO]] = [:]
  public private(set) var savedReactions: [ReactionDTO] = []
  public private(set) var deletedReactionsForMessageIDs: [UUID] = []

  public func fetchReactions(for messageID: UUID, limit: Int) async throws -> [ReactionDTO] {
    let messageReactions = reactions[messageID] ?? []
    return Array(messageReactions.sorted { $0.receivedAt > $1.receivedAt }.prefix(limit))
  }

  public func saveReaction(_ dto: ReactionDTO) async throws {
    savedReactions.append(dto)
    reactions[dto.messageID, default: []].append(dto)
  }

  public func admitReaction(_ dto: ReactionDTO) async throws -> ReactionAdmission? {
    guard var message = messages[dto.messageID] else { return nil }
    let existing = reactions[dto.messageID] ?? []
    let inserted = !existing.contains { $0.senderName == dto.senderName && $0.emoji == dto.emoji }
    if inserted {
      savedReactions.append(dto)
      reactions[dto.messageID, default: []].append(dto)
    }
    let limited = Array(
      (reactions[dto.messageID] ?? [])
        .sorted { $0.receivedAt > $1.receivedAt }
        .prefix(ReactionParser.summaryRowLimit)
    )
    let summary = ReactionParser.buildSummary(from: limited)
    message.reactionSummary = summary
    messages[dto.messageID] = message
    return ReactionAdmission(messageID: dto.messageID, summary: summary, inserted: inserted)
  }

  public func reactionExists(messageID: UUID, senderName: String, emoji: String) async throws -> Bool {
    let messageReactions = reactions[messageID] ?? []
    return messageReactions.contains { $0.senderName == senderName && $0.emoji == emoji }
  }

  public func updateMessageReactionSummary(messageID: UUID, summary: String?) async throws {
    if let message = messages[messageID] {
      messages[messageID] = MessageDTO(
        id: message.id,
        radioID: message.radioID,
        contactID: message.contactID,
        channelIndex: message.channelIndex,
        text: message.text,
        timestamp: message.timestamp,
        createdAt: message.createdAt,
        direction: message.direction,
        status: message.status,
        textType: message.textType,
        ackCode: message.ackCode,
        pathLength: message.pathLength,
        snr: message.snr,
        senderKeyPrefix: message.senderKeyPrefix,
        senderNodeName: message.senderNodeName,
        isRead: message.isRead,
        replyToID: message.replyToID,
        roundTripTime: message.roundTripTime,
        heardRepeats: message.heardRepeats,
        retryAttempt: message.retryAttempt,
        maxRetryAttempts: message.maxRetryAttempts,
        reactionSummary: summary
      )
    }
  }

  public func deleteReactionsForMessage(messageID: UUID) async throws {
    deletedReactionsForMessageIDs.append(messageID)
    reactions.removeValue(forKey: messageID)
  }

  // MARK: - Node Status Snapshots

  public var nodeStatusSnapshots: [NodeStatusSnapshotDTO] = []

  // swiftlint:disable:next function_parameter_count
  public func saveNodeStatusSnapshot(
    nodePublicKey: Data,
    batteryMillivolts: UInt16?,
    lastSNR: Double?,
    lastRSSI: Int16?,
    noiseFloor: Int16?,
    uptimeSeconds: UInt32?,
    rxAirtimeSeconds: UInt32?,
    packetsSent: UInt32?,
    packetsReceived: UInt32?,
    receiveErrors: UInt32?,
    postedCount: UInt16?,
    postPushCount: UInt16?
  ) async throws -> UUID {
    let dto = NodeStatusSnapshotDTO(
      nodePublicKey: nodePublicKey,
      batteryMillivolts: batteryMillivolts,
      lastSNR: lastSNR,
      lastRSSI: lastRSSI,
      noiseFloor: noiseFloor,
      uptimeSeconds: uptimeSeconds,
      rxAirtimeSeconds: rxAirtimeSeconds,
      packetsSent: packetsSent,
      packetsReceived: packetsReceived,
      receiveErrors: receiveErrors,
      postedCount: postedCount,
      postPushCount: postPushCount
    )
    nodeStatusSnapshots.append(dto)
    return dto.id
  }

  public func fetchLatestNodeStatusSnapshot(nodePublicKey: Data) async throws -> NodeStatusSnapshotDTO? {
    nodeStatusSnapshots
      .filter { $0.nodePublicKey == nodePublicKey }
      .sorted { $0.timestamp > $1.timestamp }
      .first
  }

  public func fetchNodeStatusSnapshots(nodePublicKey: Data, since: Date?) async throws -> [NodeStatusSnapshotDTO] {
    nodeStatusSnapshots
      .filter { $0.nodePublicKey == nodePublicKey && (since == nil || $0.timestamp >= since!) }
      .sorted { $0.timestamp < $1.timestamp }
  }

  public func saveTelemetryOnlySnapshot(
    nodePublicKey: Data,
    telemetryEntries: [TelemetrySnapshotEntry]
  ) async throws -> UUID {
    let dto = NodeStatusSnapshotDTO(
      nodePublicKey: nodePublicKey,
      telemetryEntries: telemetryEntries
    )
    nodeStatusSnapshots.append(dto)
    return dto.id
  }

  public func updateSnapshotNeighbors(id: UUID, neighbors: [NeighborSnapshotEntry]) async throws {
    if let index = nodeStatusSnapshots.firstIndex(where: { $0.id == id }) {
      let existing = nodeStatusSnapshots[index]
      nodeStatusSnapshots[index] = NodeStatusSnapshotDTO(
        id: existing.id,
        timestamp: existing.timestamp,
        nodePublicKey: existing.nodePublicKey,
        batteryMillivolts: existing.batteryMillivolts,
        lastSNR: existing.lastSNR,
        lastRSSI: existing.lastRSSI,
        noiseFloor: existing.noiseFloor,
        uptimeSeconds: existing.uptimeSeconds,
        rxAirtimeSeconds: existing.rxAirtimeSeconds,
        packetsSent: existing.packetsSent,
        packetsReceived: existing.packetsReceived,
        receiveErrors: existing.receiveErrors,
        postedCount: existing.postedCount,
        postPushCount: existing.postPushCount,
        neighborSnapshots: neighbors,
        telemetryEntries: existing.telemetryEntries,
        latitude: existing.latitude,
        longitude: existing.longitude,
        altitude: existing.altitude
      )
    }
  }

  public func updateSnapshotTelemetry(id: UUID, telemetry: [TelemetrySnapshotEntry]) async throws {
    if let index = nodeStatusSnapshots.firstIndex(where: { $0.id == id }) {
      let existing = nodeStatusSnapshots[index]
      nodeStatusSnapshots[index] = NodeStatusSnapshotDTO(
        id: existing.id,
        timestamp: existing.timestamp,
        nodePublicKey: existing.nodePublicKey,
        batteryMillivolts: existing.batteryMillivolts,
        lastSNR: existing.lastSNR,
        lastRSSI: existing.lastRSSI,
        noiseFloor: existing.noiseFloor,
        uptimeSeconds: existing.uptimeSeconds,
        rxAirtimeSeconds: existing.rxAirtimeSeconds,
        packetsSent: existing.packetsSent,
        packetsReceived: existing.packetsReceived,
        receiveErrors: existing.receiveErrors,
        postedCount: existing.postedCount,
        postPushCount: existing.postPushCount,
        neighborSnapshots: existing.neighborSnapshots,
        telemetryEntries: telemetry,
        latitude: existing.latitude,
        longitude: existing.longitude,
        altitude: existing.altitude
      )
    }
  }

  /// Non-atomic in-memory stand-in for the concrete store's atomic override.
  /// This double is never driven concurrently, so it enriches the latest
  /// in-window row or inserts a new one without the single-turn guarantee.
  /// A location fix is first-wins, mirroring `PersistenceStore`: it is written
  /// only when the target row doesn't already have one.
  public func recordNodeStatusSnapshot(
    nodePublicKey: Data,
    status: NodeStatusMetrics?,
    telemetry: [TelemetrySnapshotEntry]?,
    neighbors: [NeighborSnapshotEntry]?,
    location: NodeLocationFix?
  ) async throws -> UUID {
    if let latest = try await fetchLatestNodeStatusSnapshot(nodePublicKey: nodePublicKey),
       latest.timestamp.distance(to: .now) < NodeSnapshotPolicy.minimumInterval {
      if let telemetry { try await updateSnapshotTelemetry(id: latest.id, telemetry: telemetry) }
      if let neighbors { try await updateSnapshotNeighbors(id: latest.id, neighbors: neighbors) }
      if let location, latest.latitude == nil { applyLocation(location, to: latest.id) }
      return latest.id
    }

    let id: UUID = if let status {
      try await saveNodeStatusSnapshot(
        nodePublicKey: nodePublicKey,
        batteryMillivolts: status.batteryMillivolts,
        lastSNR: status.lastSNR,
        lastRSSI: status.lastRSSI,
        noiseFloor: status.noiseFloor,
        uptimeSeconds: status.uptimeSeconds,
        rxAirtimeSeconds: status.rxAirtimeSeconds,
        packetsSent: status.packetsSent,
        packetsReceived: status.packetsReceived,
        receiveErrors: status.receiveErrors,
        postedCount: status.postedCount,
        postPushCount: status.postPushCount
      )
    } else {
      try await saveTelemetryOnlySnapshot(
        nodePublicKey: nodePublicKey,
        telemetryEntries: telemetry ?? []
      )
    }
    if let neighbors { try await updateSnapshotNeighbors(id: id, neighbors: neighbors) }
    if let location { applyLocation(location, to: id) }
    return id
  }

  public func recordSelfTelemetrySnapshot(
    deviceID: UUID,
    radioID: UUID,
    nodePublicKey: Data,
    telemetry: [TelemetrySnapshotEntry]?,
    location: NodeLocationFix?
  ) async throws -> UUID? {
    nil
  }

  public func fetchSelfTelemetrySnapshots(
    radioID: UUID,
    nodePublicKey: Data
  ) async throws -> [NodeStatusSnapshotDTO] {
    []
  }

  /// Rewrites the stored DTO's location by index. The DTO is a value type, so an
  /// in-place mutation is a full rebuild; the mock keeps this in one helper.
  private func applyLocation(_ location: NodeLocationFix, to id: UUID) {
    guard let index = nodeStatusSnapshots.firstIndex(where: { $0.id == id }) else { return }
    let existing = nodeStatusSnapshots[index]
    nodeStatusSnapshots[index] = NodeStatusSnapshotDTO(
      id: existing.id,
      timestamp: existing.timestamp,
      nodePublicKey: existing.nodePublicKey,
      batteryMillivolts: existing.batteryMillivolts,
      lastSNR: existing.lastSNR,
      lastRSSI: existing.lastRSSI,
      noiseFloor: existing.noiseFloor,
      uptimeSeconds: existing.uptimeSeconds,
      rxAirtimeSeconds: existing.rxAirtimeSeconds,
      packetsSent: existing.packetsSent,
      packetsReceived: existing.packetsReceived,
      receiveErrors: existing.receiveErrors,
      postedCount: existing.postedCount,
      postPushCount: existing.postPushCount,
      neighborSnapshots: existing.neighborSnapshots,
      telemetryEntries: existing.telemetryEntries,
      latitude: location.latitude,
      longitude: location.longitude,
      altitude: location.altitude
    )
  }

  public func deleteOldNodeStatusSnapshots(olderThan date: Date) async throws {
    nodeStatusSnapshots.removeAll { $0.timestamp < date }
  }

  // MARK: - Pending Sends

  public var pendingSends: [UUID: PendingSendDTO] = [:]

  public func upsertPendingSend(_ dto: PendingSendDTO) async throws {
    pendingSends[dto.id] = dto
  }

  public func insertPendingSendAssigningSequence(_ dto: PendingSendDTO) async throws -> Int {
    let nextSequence = (pendingSends.values.filter { $0.radioID == dto.radioID }.map(\.sequence).max() ?? 0) + 1
    let assigned = PendingSendDTO(
      id: dto.id,
      radioID: dto.radioID,
      messageID: dto.messageID,
      kind: dto.kind,
      contactID: dto.contactID,
      channelIndex: dto.channelIndex,
      isResend: dto.isResend,
      messageText: dto.messageText,
      messageTimestamp: dto.messageTimestamp,
      localNodeName: dto.localNodeName,
      sequence: nextSequence,
      enqueuedAt: dto.enqueuedAt,
      attemptCount: dto.attemptCount,
      nextWireAttempt: dto.nextWireAttempt,
      ackCodes: dto.ackCodes,
      ackSentAt: dto.ackSentAt,
      ackDeadline: dto.ackDeadline,
      isSingleAttempt: dto.isSingleAttempt
    )
    pendingSends[dto.id] = assigned
    return nextSequence
  }

  public func savePendingAcknowledgement(
    _ dto: PendingSendDTO, replacingPendingSendID: UUID?, markSent: Bool = true
  ) async throws -> Bool {
    guard var message = messages[dto.messageID],
          message.status != .delivered,
          message.status != .failed || replacingPendingSendID != nil else { return false }
    if let replacingPendingSendID {
      guard let existing = pendingSends[replacingPendingSendID], existing.messageID == dto.messageID,
            existing.ackDeadline == nil else { return false }
      pendingSends[existing.id] = PendingSendDTO(
        id: existing.id,
        radioID: existing.radioID,
        messageID: existing.messageID,
        kind: existing.kind,
        contactID: existing.contactID,
        channelIndex: existing.channelIndex,
        isResend: existing.isResend,
        messageText: existing.messageText,
        messageTimestamp: existing.messageTimestamp,
        localNodeName: existing.localNodeName,
        sequence: existing.sequence,
        enqueuedAt: existing.enqueuedAt,
        attemptCount: existing.attemptCount,
        nextWireAttempt: existing.nextWireAttempt,
        ackCodes: dto.ackCodes,
        ackSentAt: dto.ackSentAt,
        ackDeadline: dto.ackDeadline,
        isSingleAttempt: existing.isSingleAttempt
      )
    } else if pendingSends.values.contains(where: { $0.messageID == dto.messageID }) {
      return false
    } else {
      pendingSends[dto.id] = dto
    }
    if markSent {
      message.status = .sent
    } else if message.status == .failed {
      message.status = .pending
    }
    messages[dto.messageID] = message
    return true
  }

  public func resolvePendingAcknowledgement(
    id: UUID, expectedDeadline: Date?, status: MessageStatus, ackCode: UInt32?, roundTripTime: UInt32?
  ) async throws -> Bool {
    resolvePendingAcknowledgementCallCount += 1
    await resolvePendingAcknowledgementObserver?()
    if let error = stubbedResolvePendingAcknowledgementError { throw error }
    guard let row = pendingSends[id], row.ackDeadline == expectedDeadline else { return false }
    if row.ackDeadline != nil { pendingSends[id] = nil }
    guard var message = messages[row.messageID], message.status != .delivered, message.status != .failed else { return false }
    message.status = status
    if status == .failed { message.failureSeen = false }
    if let ackCode { message.ackCode = ackCode }
    if let roundTripTime { message.roundTripTime = roundTripTime }
    messages[row.messageID] = message
    await resolvePendingAcknowledgementCompletionObserver?()
    return true
  }

  public func fetchPendingSends(radioID: UUID) async throws -> [PendingSendDTO] {
    pendingSends.values.filter { $0.radioID == radioID }.sorted { $0.sequence < $1.sequence }
  }

  public func deletePendingSend(id: UUID) async throws {
    pendingSends.removeValue(forKey: id)
  }

  public func deletePendingSendsForMessage(messageID: UUID) async throws {
    let matchingIDs = pendingSends.values.filter { $0.messageID == messageID }.map(\.id)
    for id in matchingIDs {
      pendingSends.removeValue(forKey: id)
    }
  }

  public func hasPendingSend(messageID: UUID) async throws -> Bool {
    pendingSends.values.contains { $0.messageID == messageID }
  }

  @discardableResult
  public func preparePendingSendAttempt(messageID: UUID) async throws -> (pendingSendID: UUID, attemptCount: Int)? {
    guard let row = pendingSends.values.first(where: { $0.messageID == messageID && $0.ackDeadline == nil }) else { return nil }
    if row.kind == .dm, row.attemptCount == 0, !row.isResend, !row.isSingleAttempt,
       var message = messages[messageID], message.radioID == row.radioID,
       message.reactionTargetMessageID == nil, message.status == .failed {
      message.status = .pending
      messages[messageID] = message
    }
    let nextCount = (row.attemptCount ?? 0) + 1
    pendingSends[row.id] = PendingSendDTO(
      id: row.id,
      radioID: row.radioID,
      messageID: row.messageID,
      kind: row.kind,
      contactID: row.contactID,
      channelIndex: row.channelIndex,
      isResend: row.isResend,
      messageText: row.messageText,
      messageTimestamp: row.messageTimestamp,
      localNodeName: row.localNodeName,
      sequence: row.sequence,
      enqueuedAt: row.enqueuedAt,
      attemptCount: nextCount,
      nextWireAttempt: row.nextWireAttempt,
      ackCodes: row.ackCodes,
      ackSentAt: row.ackSentAt,
      ackDeadline: row.ackDeadline,
      isSingleAttempt: row.isSingleAttempt
    )
    return (row.id, nextCount)
  }

  public func pendingSendWireAttempt(id: UUID) async throws -> UInt8? {
    guard let row = pendingSends[id], row.ackDeadline == nil else { return nil }
    return row.nextWireAttempt
  }

  public func queuedDirectMessageWireAttempts() async throws -> [QueuedDirectMessageWireAttempt] {
    pendingSends.values
      .filter { $0.ackDeadline == nil && $0.kind == .dm && $0.nextWireAttempt > 0 }
      .sorted { $0.sequence < $1.sequence }
      .compactMap { row in
        guard let message = messages[row.messageID],
              message.channelIndex == nil,
              message.status != .delivered else { return nil }
        return QueuedDirectMessageWireAttempt(
          pendingSendID: row.id,
          messageID: row.messageID,
          timestamp: message.timestamp,
          text: message.text,
          consumedAttempts: row.nextWireAttempt
        )
      }
  }

  public func deliverQueuedDirectMessage(
    pendingSendID: UUID,
    ackCode: UInt32,
    roundTripTime: UInt32?
  ) async throws -> MessageDTO? {
    guard let row = pendingSends[pendingSendID], row.ackDeadline == nil, row.kind == .dm else { return nil }
    guard var message = messages[row.messageID],
          message.channelIndex == nil,
          message.status != .delivered else { return nil }
    message.status = .delivered
    message.ackCode = ackCode
    if let roundTripTime {
      message.roundTripTime = roundTripTime
    }
    messages[row.messageID] = message
    pendingSends[pendingSendID] = nil
    return message
  }

  public func setPendingSendWireAttempt(id: UUID, to next: UInt8) async throws -> Bool {
    guard let row = pendingSends[id], row.ackDeadline == nil else { return false }
    pendingSends[id] = PendingSendDTO(
      id: row.id,
      radioID: row.radioID,
      messageID: row.messageID,
      kind: row.kind,
      contactID: row.contactID,
      channelIndex: row.channelIndex,
      isResend: row.isResend,
      messageText: row.messageText,
      messageTimestamp: row.messageTimestamp,
      localNodeName: row.localNodeName,
      sequence: row.sequence,
      enqueuedAt: row.enqueuedAt,
      attemptCount: row.attemptCount,
      nextWireAttempt: next,
      ackCodes: row.ackCodes,
      ackSentAt: row.ackSentAt,
      ackDeadline: row.ackDeadline,
      isSingleAttempt: row.isSingleAttempt
    )
    return true
  }

  // MARK: - Test Helpers

  /// Resets all storage and recorded invocations
  public func reset() {
    messages = [:]
    contacts = [:]
    channels = [:]
    blockedChannelSenders = [:]
    debugLogEntries = []
    mockRxLogEntries = []
    linkPreviews = [:]
    pendingSends = [:]
    roomMessages = [:]
    discoveredNodes = [:]
    reactions = [:]
    nodeStatusSnapshots = []
    savedTracePaths = [:]
    savedMessages = []
    savedContacts = []
    savedChannels = []
    savedReactions = []
    savedRoomMessages = []
    deletedContactIDs = []
    deletedChannelIDs = []
    deletedMessagesForContactIDs = []
    deletedReactionsForMessageIDs = []
    deletedMessagesForChannelCalls = []
    updatedMessageStatuses = []
    updatedMessageAcks = []
    updatedRoomMessageStatuses = []
  }
}
