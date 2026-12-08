import Foundation
import MeshCore

public extension MessageService {
  // MARK: - Send Channel Message

  /// Sends a broadcast message to a channel.
  ///
  /// Channel messages are broadcast to all devices listening on the specified channel.
  /// A radio acknowledgement confirms acceptance for transmission.
  ///
  /// - Parameters:
  ///   - text: The message text to broadcast. Bounded by
  ///     `ProtocolLimits.maxChannelMessageLength(nodeNameByteCount:)`.
  ///   - channelIndex: The channel index (0-7)
  ///   - radioID: The local device ID
  ///   - textType: The text encoding type (defaults to `.plain`)
  ///
  /// - Returns: The ID of the created message
  ///
  /// - Throws:
  ///   - `MessageServiceError.messageTooLong` if user text exceeds
  ///     `ProtocolLimits.maxChannelMessageLength(nodeNameByteCount:)`
  ///   - `MessageServiceError.channelNotFound` if channel index is invalid
  ///   - `MessageServiceError.sessionError` if MeshCore send fails
  ///
  /// # Example
  ///
  /// ```swift
  /// let messageID = try await messageService.sendChannelMessage(
  ///     text: "Hello channel!",
  ///     channelIndex: 0,
  ///     radioID: device.id
  /// )
  /// ```
  func sendChannelMessage(
    text: String,
    channelIndex: UInt8,
    radioID: UUID,
    textType: TextType = .plain
  ) async throws -> (id: UUID, timestamp: UInt32) {
    // retireInlineSends waits until the Sent write in this function finishes.
    try beginInlineSend()
    defer { endInlineSend() }
    let prepared = try await prepareChannelMessage(text, radioID: radioID)

    let messageID = UUID()
    let timestamp = UInt32(Date().timeIntervalSince1970)

    // Save message to store as pending first
    let messageDTO = createOutgoingChannelMessage(
      id: messageID,
      radioID: radioID,
      channelIndex: channelIndex,
      text: prepared.text,
      timestamp: timestamp,
      textType: textType,
      mcoImageSenderName: prepared.mcoImageSenderName
    )
    try await dataStore.saveMessage(messageDTO)
    await harvestOutgoingDatagramPathsIfNeeded(messageDTO)
    await heardRepeatsService?.noteSentChannelMessage(channelIndex: channelIndex, timestamp: timestamp)

    do {
      let transmission = try await channelTransmission(
        text: prepared.text,
        senderNodeName: prepared.mcoImageSenderName,
        radioID: radioID
      )
      try await withPoolBackoff(transientCode: channelPoolErrorCode(transmission), config: config.poolBackoff, logger: logger) {
        try await sendChannelMessageWithScope(
          transmission,
          channelIndex: channelIndex,
          radioID: radioID,
          timestamp: Date(timeIntervalSince1970: TimeInterval(timestamp))
        )
      }
    } catch {
      statusEventBroadcaster.yield(.failed(messageID: messageID))
      try await failMessageAndRethrow(error, messageID: messageID)
    }

    #if DEBUG
      if let gate = inlineSendAcceptedGateForTesting { await gate() }
    #endif

    // Preserve radio acceptance if updating the local record fails.
    do {
      try await dataStore.updateMessageStatus(id: messageID, status: .sent)
      statusEventBroadcaster.yield(.statusResolved(messageID: messageID, status: .sent, roundTripTime: nil))
      if let channel = try await dataStore.fetchChannel(radioID: radioID, index: channelIndex) {
        try await dataStore.updateChannelLastMessage(channelID: channel.id, date: Date())
      }
    } catch {
      logger.warning("Inline channel bookkeeping failed after radio acceptance messageID=\(messageID): \(String(describing: error))")
    }

    return (id: messageID, timestamp: timestamp)
  }

  /// Validates the radio's current text budget and saves the Message before queue admission.
  internal func createPendingChannelMessage(
    text: String,
    channelIndex: UInt8,
    radioID: UUID,
    textType: TextType = .plain
  ) async throws -> MessageDTO {
    let prepared = try await prepareChannelMessage(text, radioID: radioID)

    let messageID = UUID()
    let timestamp = UInt32(Date().timeIntervalSince1970)

    let messageDTO = createOutgoingChannelMessage(
      id: messageID,
      radioID: radioID,
      channelIndex: channelIndex,
      text: prepared.text,
      timestamp: timestamp,
      textType: textType,
      mcoImageSenderName: prepared.mcoImageSenderName
    )
    try await dataStore.saveMessage(messageDTO)
    await harvestOutgoingDatagramPathsIfNeeded(messageDTO)
    await heardRepeatsService?.noteSentChannelMessage(channelIndex: channelIndex, timestamp: timestamp)

    return messageDTO
  }

  /// An RX row saved before the message is attached here. A later row is attached by `processForRepeats`.
  /// The harvest writes only while `HeardRepeatsService` still owns this radio.
  private func harvestOutgoingDatagramPathsIfNeeded(_ message: MessageDTO) async {
    guard message.isOutgoing, message.isClocklessChannelDatagram else { return }
    await datagramPathHarvest?(message)
  }

  /// Sends an already-created pending channel message.
  func sendPendingChannelMessage(messageID: UUID) async throws {
    let outcome = try await sendPendingChannelMessageOutcome(messageID: messageID)
    if case let .failed(error, _) = outcome {
      throw error
    }
  }

  @discardableResult
  internal func sendPendingChannelMessageOutcome(messageID: UUID) async throws -> ChannelSendOutcome {
    // Catch 1: validation guards + send + status flip. Validation lives
    // inside the do/catch so a missing message or missing channel index
    // consistently writes `.failed` to the DB before propagating — paired
    // with the queue's outer catch, which fires `notifyMessageFailed`.
    // A failure before .sent is committed means the user should see
    // .failed (retry button visible).
    let radioID: UUID
    let channelIndex: UInt8
    let messageTimestamp: UInt32
    var sentDatagram = false
    do {
      guard let message = try await dataStore.fetchMessage(id: messageID) else {
        throw MessageServiceError.sendFailed("Message not found")
      }
      guard let idx = message.channelIndex else {
        throw MessageServiceError.sendFailed("Not a channel message")
      }
      radioID = message.radioID
      channelIndex = idx
      messageTimestamp = message.timestamp

      let isReaction = message.reactionTargetMessageID != nil
      let alreadyAccepted = isReaction && (acceptedChannelReactions.contains(messageID) || message.status == .sent)
      if !alreadyAccepted {
        let transmission = try await channelTransmission(
          text: message.text,
          senderNodeName: message.senderNodeName,
          radioID: radioID
        )
        if case .datagram = transmission {
          sentDatagram = true
          // Group data carries no clock, so echo matching anchors on this row's `timestamp`.
          // Stamp air time, not enqueue time, so a send parked while disconnected still matches.
          try await dataStore.updateMessageTimestamp(id: messageID, timestamp: UInt32(Date().timeIntervalSince1970))
        }
        try await withPoolBackoff(transientCode: channelPoolErrorCode(transmission), config: config.poolBackoff, logger: logger) {
          try await sendChannelMessageWithScope(
            transmission,
            channelIndex: channelIndex,
            radioID: radioID,
            timestamp: Date(timeIntervalSince1970: TimeInterval(message.timestamp))
          )
        }
        if isReaction { acceptedChannelReactions.insert(messageID) }
      }
      do {
        try await dataStore.updateMessageStatus(id: messageID, status: .sent)
        if isReaction {
          await notifyOutgoingReactionAccepted(messageID: messageID)
          acceptedChannelReactions.remove(messageID)
        }
      } catch {
        if isReaction { throw MessageServiceError.persistenceError(error) }
        throw error
      }
    } catch {
      if error is CancellationError || Task.isCancelled {
        throw CancellationError()
      }
      if case MessageServiceError.persistenceError = error {
        return .failed(error: error, sentDatagram: sentDatagram)
      }
      let wrapped = try await recordMessageFailure(error, messageID: messageID)
      return .failed(error: wrapped, sentDatagram: sentDatagram)
    }

    // Catch 2: post-status bookkeeping. Status is already .sent in DB; the
    // radio broadcast happened. A failure here is logged but does not mark
    // .failed — that would corrupt the user-visible delivery state. The
    // bookkeeping (channel last-message timestamp, sent event) is
    // best-effort metadata that next-load or next-ack will reconverge.
    do {
      statusEventBroadcaster.yield(.statusResolved(messageID: messageID, status: .sent, roundTripTime: nil))
      if let channel = try await dataStore.fetchChannel(radioID: radioID, index: channelIndex) {
        try await dataStore.updateChannelLastMessage(channelID: channel.id, date: Date())
      }
    } catch {
      logger.warning("Channel post-status bookkeeping failed messageID=\(messageID) status=.sent already committed: \(String(describing: error))")
    }
    return .sent(timestamp: messageTimestamp, sentDatagram: sentDatagram)
  }

  /// Recovery keeps the wire timestamp; a user resend stamps a new one. An MCOimg keeps the nonce prepared before admission.
  /// Returns that timestamp so reaction indexing matches the send.
  @discardableResult
  func resendChannelMessage(
    messageID: UUID,
    preserveTimestamp: Bool = false
  ) async throws -> UInt32 {
    let outcome = try await resendChannelMessageOutcome(
      messageID: messageID,
      preserveTimestamp: preserveTimestamp
    )
    switch outcome {
    case let .sent(timestamp, _):
      return timestamp
    case let .failed(error, _):
      throw error
    }
  }

  internal func resendChannelMessageOutcome(
    messageID: UUID,
    preserveTimestamp: Bool = false
  ) async throws -> ChannelSendOutcome {
    // Publish .resent after .sent commits, even if send-count bookkeeping fails.
    var sentCommitted = false
    var sentDatagram = false

    let wireTimestamp: UInt32
    do {
      guard let message = try await dataStore.fetchMessage(id: messageID) else {
        throw MessageServiceError.sendFailed("Message not found")
      }
      guard let channelIndex = message.channelIndex else {
        throw MessageServiceError.sendFailed("Not a channel message")
      }

      let wireDate: Date
      if preserveTimestamp {
        wireTimestamp = message.timestamp
        wireDate = Date(timeIntervalSince1970: TimeInterval(wireTimestamp))
      } else {
        let now = Date()
        wireTimestamp = UInt32(now.timeIntervalSince1970)
        wireDate = now
      }

      if !preserveTimestamp {
        try await dataStore.prepareChannelMessageResend(id: messageID, timestamp: wireTimestamp)
      }
      await heardRepeatsService?.noteSentChannelMessage(channelIndex: channelIndex, timestamp: wireTimestamp)
      let isReaction = message.reactionTargetMessageID != nil
      let alreadyAccepted = isReaction && (
        acceptedChannelReactions.contains(messageID) || (preserveTimestamp && message.status == .sent)
      )
      if !alreadyAccepted {
        let transmission = try await channelTransmission(
          text: message.text,
          senderNodeName: message.senderNodeName,
          radioID: message.radioID
        )
        if case .datagram = transmission {
          sentDatagram = true
          if preserveTimestamp {
            // Group data has no wire clock to preserve; anchor echo matching on air time.
            try await dataStore.updateMessageTimestamp(id: messageID, timestamp: UInt32(Date().timeIntervalSince1970))
          }
        }
        try await withPoolBackoff(transientCode: channelPoolErrorCode(transmission), config: config.poolBackoff, logger: logger) {
          try await sendChannelMessageWithScope(
            transmission,
            channelIndex: channelIndex,
            radioID: message.radioID,
            timestamp: wireDate
          )
        }
        if isReaction { acceptedChannelReactions.insert(messageID) }
      }
      do {
        try await dataStore.updateMessageStatus(id: messageID, status: .sent)
        if isReaction {
          await notifyOutgoingReactionAccepted(messageID: messageID)
          acceptedChannelReactions.remove(messageID)
        }
      } catch {
        if isReaction { throw MessageServiceError.persistenceError(error) }
        throw error
      }
      sentCommitted = true
    } catch {
      if error is CancellationError || Task.isCancelled {
        throw CancellationError()
      }
      if case MessageServiceError.persistenceError = error {
        return .failed(error: error, sentDatagram: sentDatagram)
      }
      let wrapped = try await recordMessageFailure(error, messageID: messageID)
      return .failed(error: wrapped, sentDatagram: sentDatagram)
    }

    // Status is already .sent. A send-count failure cannot undo radio acceptance.
    do {
      _ = try await dataStore.incrementMessageSendCount(id: messageID)
    } catch {
      logger.warning("Resend post-status bookkeeping failed messageID=\(messageID) status=.sent already committed: \(String(describing: error))")
    }

    if sentCommitted {
      statusEventBroadcaster.yield(.resent(messageID: messageID))
    }

    return .sent(timestamp: wireTimestamp, sentDatagram: sentDatagram)
  }

  private func channelPoolErrorCode(_ transmission: ChannelTransmission) -> UInt8 {
    switch transmission {
    case .text:
      FirmwareDeviceErrorCode.channelMessageNotFound
    case .datagram:
      FirmwareDeviceErrorCode.channelDataTableFull
    }
  }

  private func createOutgoingChannelMessage(
    id: UUID,
    radioID: UUID,
    channelIndex: UInt8,
    text: String,
    timestamp: UInt32,
    textType: TextType,
    mcoImageSenderName: String?
  ) -> MessageDTO {
    let message = Message(
      id: id,
      radioID: radioID,
      channelIndex: channelIndex,
      text: text,
      timestamp: timestamp,
      directionRawValue: MessageDirection.outgoing.rawValue,
      statusRawValue: MessageStatus.pending.rawValue,
      textTypeRawValue: textType.rawValue
    )
    if let mcoImageSenderName {
      // The datagram sender. A later node rename must not change this field.
      message.senderNodeName = mcoImageSenderName
    }
    return MessageDTO(from: message)
  }

  /// Cap user text so `"name: " + text` fits `maxChannelMessageTotalLength`.
  /// Firmware prepends the name before encrypting; an extra AES block overflows the RX log.
  func rejectIfChannelTextTooLong(_ text: String, radioID: UUID) async throws {
    let nodeNameByteCount: Int = if let name = try? await dataStore.fetchDevice(radioID: radioID)?.nodeName {
      name.utf8.count
    } else {
      ProtocolLimits.maxUsableNameBytes
    }
    let maxBytes = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: nodeNameByteCount)
    guard text.utf8.count <= maxBytes else {
      throw MessageServiceError.messageTooLong
    }
  }
}

extension MessageService {
  enum ChannelSendOutcome: Sendable {
    case sent(timestamp: UInt32, sentDatagram: Bool)
    case failed(error: any Error, sentDatagram: Bool)
  }
}
