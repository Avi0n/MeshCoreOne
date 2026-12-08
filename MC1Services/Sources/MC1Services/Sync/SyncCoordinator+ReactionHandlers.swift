import Foundation

// MARK: - Reaction Handlers

extension SyncCoordinator {
  /// Persists the reaction if unseen and broadcasts `.reactionReceived`; returns whether it was saved.
  @discardableResult
  func persistReactionIfNew(
    _ reactionDTO: ReactionDTO,
    dependencies: SyncDependencies,
    directMessage: (scope: ReceiveScope, contact: ContactDTO)? = nil
  ) async -> Bool {
    let exists = try? await dependencies.dataStore.reactionExists(
      messageID: reactionDTO.messageID,
      senderName: reactionDTO.senderName,
      emoji: reactionDTO.emoji
    )

    guard exists != true else { return false }

    if let result = await dependencies.reactionService.persistReactionAndUpdateSummary(
      reactionDTO,
      using: dependencies.dataStore,
      directMessage: directMessage
    ) {
      if let (scope, contact) = directMessage {
        guard await (try? dependencies.dataStore.currentDirectMessageContact(contact, scope: scope)) != nil,
              scope.isCurrent else { return false }
      }
      dataEventBroadcaster.yield(.reactionReceived(
        messageID: result.messageID, summary: result.summary,
        scope: directMessage?.scope, contact: directMessage?.contact
      ))
    }

    return true
  }

  /// Returns `true` if `text` was consumed as a reaction.
  func handleDMReaction(
    text: String,
    contact: ContactDTO,
    radioID: UUID,
    dependencies: SyncDependencies,
    scope: ReceiveScope? = nil
  ) async -> Bool {
    guard scope?.isCurrent != false else { return true }
    let directMessage = scope.map { (scope: $0, contact: contact) }

    if let mcoReaction = MeshCoreOpenReactionParser.parse(text) {
      return await handleMCODMReaction(
        mcoReaction,
        rawText: text,
        contact: contact,
        radioID: radioID,
        dependencies: dependencies,
        directMessage: directMessage
      )
    }

    guard let parsed = ReactionParser.parseDM(text) else { return false }

    if let targetMessageID = await dependencies.reactionService.findDMTargetMessage(
      messageHash: parsed.messageHash,
      contactID: contact.id
    ) {
      let reactionDTO = ReactionDTO(
        messageID: targetMessageID,
        emoji: parsed.emoji,
        senderName: contact.displayName,
        messageHash: parsed.messageHash,
        rawText: text,
        contactID: contact.id,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies, directMessage: directMessage) {
        logger.debug("Saved DM reaction \(parsed.emoji) to message \(targetMessageID)")
      }

      return true
    }

    if let targetMessage = try? await dependencies.dataStore.findDMMessageForReaction(
      radioID: radioID,
      contactID: contact.id,
      messageHash: parsed.messageHash,
      limit: 200
    ) {
      let reactionDTO = ReactionDTO(
        messageID: targetMessage.id,
        emoji: parsed.emoji,
        senderName: contact.displayName,
        messageHash: parsed.messageHash,
        rawText: text,
        contactID: contact.id,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies, directMessage: directMessage) {
        logger.debug("Saved DM reaction \(parsed.emoji) to message \(targetMessage.id) (from DB)")
      }

      return true
    }

    await dependencies.reactionService.queuePendingDMReaction(
      parsed: parsed,
      contactID: contact.id,
      senderName: contact.displayName,
      rawText: text,
      radioID: radioID,
      directMessage: directMessage
    )

    logger.debug("Queued pending DM reaction \(parsed.emoji)")
    return true
  }

  /// Returns `true` if `text` was consumed as a reaction.
  func handleChannelReaction(
    text: String,
    channelIndex: UInt8,
    senderNodeName: String?,
    selfNodeName: String,
    radioID: UUID,
    dependencies: SyncDependencies
  ) async -> Bool {
    if let mcoReaction = MeshCoreOpenReactionParser.parse(text) {
      return await handleMCOChannelReaction(
        mcoReaction,
        rawText: text,
        channelIndex: channelIndex,
        senderNodeName: senderNodeName,
        selfNodeName: selfNodeName,
        radioID: radioID,
        dependencies: dependencies
      )
    }

    guard let parsed = dependencies.reactionService.tryProcessAsReaction(text) else { return false }

    let senderName = senderNodeName ?? "Unknown"

    if let targetMessageID = await dependencies.reactionService.findTargetMessage(
      parsed: parsed,
      channelIndex: channelIndex
    ) {
      let reactionDTO = ReactionDTO(
        messageID: targetMessageID,
        emoji: parsed.emoji,
        senderName: senderName,
        messageHash: parsed.messageHash,
        rawText: text,
        channelIndex: channelIndex,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies) {
        logger.debug("Saved reaction \(parsed.emoji) to message \(targetMessageID)")
      }

      return true
    }

    logger.debug("DB lookup: selfNodeName='\(selfNodeName)', targetSender=\(parsed.targetSender), hash=\(parsed.messageHash)")

    if let targetMessage = try? await dependencies.dataStore.findChannelMessageForReaction(
      radioID: radioID,
      channelIndex: channelIndex,
      parsedReaction: parsed,
      localNodeName: selfNodeName.isEmpty ? nil : selfNodeName,
      limit: 200
    ) {
      let targetMessageID = targetMessage.id
      let reactionDTO = ReactionDTO(
        messageID: targetMessageID,
        emoji: parsed.emoji,
        senderName: senderName,
        messageHash: parsed.messageHash,
        rawText: text,
        channelIndex: channelIndex,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies) {
        if let target = targetMessage.channelReactionTarget(localNodeName: selfNodeName.isEmpty ? nil : selfNodeName) {
          // Index for future reactions (pending matches not needed here since
          // message exists in DB, so pending reactions would also match via DB fallback)
          _ = await dependencies.reactionService.indexMessage(
            id: targetMessageID,
            channelIndex: channelIndex,
            target: target
          )
        }

        logger.debug("Saved reaction \(parsed.emoji) to message \(targetMessageID) via DB lookup")
      }

      return true
    }

    await dependencies.reactionService.queuePendingReaction(
      parsed: parsed,
      channelIndex: channelIndex,
      senderNodeName: senderName,
      rawText: text,
      radioID: radioID
    )
    return true
  }

  // MARK: - meshcore-open Reaction Handlers

  /// Matches against stored candidates by Dart hash; unmatched reactions are dropped without queuing.
  private func handleMCODMReaction(
    _ mcoReaction: ParsedMCOReaction,
    rawText: String,
    contact: ContactDTO,
    radioID: UUID,
    dependencies: SyncDependencies,
    directMessage: (scope: ReceiveScope, contact: ContactDTO)?
  ) async -> Bool {
    guard let candidates = try? await dependencies.dataStore.fetchDMMessageCandidates(
      radioID: radioID,
      contactID: contact.id,
      limit: 200
    ), !candidates.isEmpty else {
      logger.debug("MCO DM reaction \(mcoReaction.emoji): no candidates found")
      return true
    }

    for candidate in candidates {
      if ReactionParser.isReactionText(candidate.text, isDM: true) { continue }

      let candidateHash = MeshCoreOpenReactionParser.computeReactionHash(
        timestamp: candidate.reactionTimestamp,
        senderName: nil,
        text: candidate.text
      )

      guard candidateHash == mcoReaction.dartHash else { continue }

      let reactionDTO = ReactionDTO(
        messageID: candidate.id,
        emoji: mcoReaction.emoji,
        senderName: contact.displayName,
        messageHash: mcoReaction.dartHash,
        rawText: rawText,
        contactID: contact.id,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies, directMessage: directMessage) {
        logger.debug("Saved MCO DM reaction \(mcoReaction.emoji) to message \(candidate.id)")
      }
      return true
    }

    logger.debug("MCO DM reaction \(mcoReaction.emoji): no hash match found")
    return true
  }

  /// Matches against stored candidates by Dart hash; unmatched reactions are dropped without queuing.
  private func handleMCOChannelReaction(
    _ mcoReaction: ParsedMCOReaction,
    rawText: String,
    channelIndex: UInt8,
    senderNodeName: String?,
    selfNodeName: String,
    radioID: UUID,
    dependencies: SyncDependencies
  ) async -> Bool {
    let senderName = senderNodeName ?? "Unknown"

    guard let candidates = try? await dependencies.dataStore.fetchChannelMessageCandidates(
      radioID: radioID,
      channelIndex: channelIndex,
      limit: 200
    ), !candidates.isEmpty else {
      logger.debug("MCO channel reaction \(mcoReaction.emoji): no candidates found")
      return true
    }

    for candidate in candidates {
      if ReactionParser.isReactionText(candidate.text, isDM: false) { continue }
      if candidate.isChannelMCOImage || candidate.isChannelMeshSeq { continue }

      let candidateSenderName: String? = if candidate.direction == .outgoing {
        selfNodeName.isEmpty ? nil : selfNodeName
      } else {
        candidate.senderNodeName
      }

      let candidateHash = MeshCoreOpenReactionParser.computeReactionHash(
        timestamp: candidate.reactionTimestamp,
        senderName: candidateSenderName,
        text: candidate.text
      )

      guard candidateHash == mcoReaction.dartHash else { continue }

      let reactionDTO = ReactionDTO(
        messageID: candidate.id,
        emoji: mcoReaction.emoji,
        senderName: senderName,
        messageHash: mcoReaction.dartHash,
        rawText: rawText,
        channelIndex: channelIndex,
        radioID: radioID
      )
      if await persistReactionIfNew(reactionDTO, dependencies: dependencies) {
        logger.debug("Saved MCO channel reaction \(mcoReaction.emoji) to message \(candidate.id)")
      }
      return true
    }

    logger.debug("MCO channel reaction \(mcoReaction.emoji): no hash match found")
    return true
  }
}
