import Foundation
import MC1Services

extension ChatTimeline {
  // MARK: - Populate

  private static let maxSearchJumpWindow = 2000

  /// Populates and bakes the first page or refreshes the loaded window.
  /// Returns `.unavailable` when no writer or data store is available.
  func open(
    _ conversation: ChatConversationType,
    reactions: ReactionIndexing?,
    populateMode: ChatPopulateMode,
    includingSortDate: Date? = nil,
    olderContextCount: Int = 0,
    maxWindowLimit: Int? = nil
  ) async -> ChatTimelinePopulator.Outcome {
    guard !Task.isCancelled else { return .cancelled }
    self.conversation = conversation
    let boundWriter = writer
    var outcome = ChatTimelinePopulator.Outcome.unavailable
    defer {
      if self.writer === boundWriter { completePopulate(outcome) }
    }
    guard let writer = boundWriter else { return outcome }
    // A zero-unread interactive open already presents at the bottom.
    // Freeze its divider before Populate can see a newer unread count.
    if role == .interactive, !openAnchorState.hasUnread {
      bake.dividerComputed = true
    }
    #if DEBUG
      if let error = testPopulateError {
        writer.beginLoading()
        writer.markLoaded()
        outcome = .failed(error)
        return outcome
      }
      coordinator?.testPopulateFetchError = testPopulateFetchError
    #endif
    let context = reactions.map { indexing in
      ChatTimelinePopulator.ReactionIndexingContext(
        reactionService: indexing.service,
        scope: indexing.scope
      )
    }
    guard let coordinator else { return outcome }
    do {
      outcome = try await writer.performWindowOperation {
        try Task.checkCancellation()
        guard writer.isCurrent, self.writer === writer else { throw CancellationError() }
        // Read the oldest date inside the lane so Populate preserves history
        // fetched by an earlier page operation.
        let refreshWindow = populateMode == .refreshWindow
          && coordinator.conversationID == conversation.coordinatorID
          && coordinator.renderState.phase == .loaded
        let existingOldest: Date? = refreshWindow ? coordinator.messages.map(\.sortDate).min() : nil
        let anchorSortDate: Date? = [existingOldest, includingSortDate].compactMap(\.self).min()
        return await ChatTimelinePopulator.populate(
          conversation,
          writer: writer,
          dataStore: dataStoreProvider(),
          bake: bake,
          envInputs: envInputs,
          senderTables: senderTablesProvider,
          postApply: postApply,
          anchorSortDate: anchorSortDate,
          olderContextCount: olderContextCount,
          maxWindowLimit: maxWindowLimit,
          isCurrent: { self.writer === writer && self.coordinator === coordinator && writer.isCurrent }
        )
      }
    } catch is CancellationError {
      outcome = .cancelled
    } catch {
      outcome = .failed(error)
    }
    if case .loaded = outcome,
       let context,
       let dataStore = dataStoreProvider() {
      await ChatTimelinePopulator.indexMessagesForReactions(
        coordinator.messages,
        scope: context.scope,
        reactionService: context.reactionService,
        dataStore: dataStore,
        writer: writer
      )
    }
    return outcome
  }

  /// Ensures a target message from search is loaded and baked in a single bounded window fetch.
  func ensureMessageLoadedForSearch(
    id: UUID,
    sortDate: Date,
    reactions: ReactionIndexing?
  ) async -> Bool {
    guard !Task.isCancelled, let coordinator, let writer, let conversation else { return false }
    if itemIndexByID[id] != nil { return true }
    if messagesByID[id] != nil {
      return await awaitBakedItem(id: id, coordinator: coordinator, writer: writer)
    }

    let floorLimit = max(coordinator.renderState.totalFetchedCount, ChatCoordinator.pageSize)
    let outcome = await open(
      conversation,
      reactions: reactions,
      populateMode: .refreshWindow,
      includingSortDate: sortDate,
      olderContextCount: ChatCoordinator.dividerReadContext,
      maxWindowLimit: max(floorLimit, Self.maxSearchJumpWindow)
    )
    guard case .loaded = outcome, !Task.isCancelled else { return false }
    return await awaitBakedItem(id: id, coordinator: coordinator, writer: writer)
  }

  private func awaitBakedItem(
    id: UUID,
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter
  ) async -> Bool {
    while !Task.isCancelled,
          self.coordinator === coordinator,
          self.writer === writer,
          writer.isCurrent {
      if itemIndexByID[id] != nil { return true }
      guard messagesByID[id] != nil else { return false }
      let generation = coordinator.renderStateID
      await coordinator.buildItemsTask?.value
      if itemIndexByID[id] != nil { return true }
      guard coordinator.renderStateID != generation else { return false }
    }
    return false
  }

  // MARK: - Paging

  /// Loads the next older page for the open conversation, prepends it, and
  /// rebakes. Returns the newly loaded messages (reaction-filtered and
  /// deduplicated) for caller-side bookkeeping such as sender registration
  /// and reaction indexing; empty when skipped (already loading, end of
  /// history, or unbound). Fetch errors throw after the spinner retires.
  @discardableResult
  func loadOlder() async throws -> [MessageDTO] {
    guard let coordinator, let writer, let conversation, let dataStore = dataStoreProvider() else { return [] }
    do {
      return try await writer.performWindowOperation {
        try Task.checkCancellation()
        guard !coordinator.renderState.isLoadingOlder,
              coordinator.renderState.hasMoreMessages else { return [] }

        writer.updateRenderState { $0.with(isLoadingOlder: true) }

        do {
          let currentOffset = coordinator.renderState.totalFetchedCount
          var olderMessages: [MessageDTO]
          let isDM: Bool

          switch conversation {
          case let .dm(contact):
            isDM = true
            olderMessages = try await dataStore.fetchMessages(
              contactID: contact.id,
              limit: ChatCoordinator.pageSize,
              offset: currentOffset
            )
          case let .channel(channel):
            isDM = false
            olderMessages = try await dataStore.fetchMessages(
              radioID: channel.radioID,
              channelIndex: channel.index,
              limit: ChatCoordinator.pageSize,
              offset: currentOffset
            )
          }

          #if DEBUG
            await loadOlderInterleaveHook?()
            if let error = loadOlderTestError {
              throw error
            }
          #endif

          try Task.checkCancellation()

          // Offsets count unfiltered rows, so end-of-history and the next
          // page's offset both derive from the raw fetch count.
          let unfilteredCount = olderMessages.count
          writer.updateRenderState { current in
            current.with(
              hasMoreMessages: unfilteredCount < ChatCoordinator.pageSize ? false : current.hasMoreMessages,
              totalFetchedCount: current.totalFetchedCount + unfilteredCount
            )
          }

          olderMessages = bake.filterOutgoingReactionMessages(olderMessages, isDM: isDM)

          // An in-flight admission can land a message this fetch also carries;
          // drop rows already present so the prepend cannot duplicate them.
          let existingIDs = Set(coordinator.messages.map(\.id))
          olderMessages = olderMessages.filter { !existingIDs.contains($0.id) }

          await bake.precomputeOffMain(for: olderMessages, envInputs: envInputs, priority: .userInitiated)
          try Task.checkCancellation()

          // Re-run same-sender reordering so clusters split across the
          // page boundary stay grouped.
          writer.prepend(olderMessages)
          let reordered = MessageDTO.reorderSameSenderClusters(coordinator.messages)
          writer.replaceMessagesPreservingByID(reordered)

          // Retire the spinner before rebake. `updateRenderState` bumps
          // `renderStateID`; doing it after would invalidate the just-launched build.
          writer.updateRenderState { $0.with(isLoadingOlder: false) }

          bake.bakeAll(
            messages: coordinator.messages,
            writer: writer,
            envInputs: envInputs,
            senderTables: senderTablesProvider(),
            postApply: postApply
          )
          return olderMessages
        } catch is CancellationError {
          writer.updateRenderState { $0.with(isLoadingOlder: false) }
          return []
        } catch {
          writer.updateRenderState { $0.with(isLoadingOlder: false) }
          throw error
        }
      }
    } catch is CancellationError {
      return []
    } catch {
      throw error
    }
  }

  // MARK: - Admission

  /// Result of `admit`: whether the row was inserted, and the same-sender
  /// cluster-end pair when the previous last incoming avatar should drop onto
  /// the new tail.
  struct Admission: Equatable {
    struct Handoff: Equatable, Sendable {
      let fromID: UUID
      let toID: UUID
      let identity: IncomingAvatarIdentity
    }

    let inserted: Bool
    let handoff: Handoff?

    static let ignored = Admission(inserted: false, handoff: nil)
  }

  /// Admits a message into the open timeline: dedupes against the loaded
  /// window and appends the message and its baked render item in one call
  /// frame, so the row lands already carrying its preview fragment. Returns
  /// `.ignored` when the message was already present or the timeline is unbound
  /// (a stale writer drops the append at the coordinator).
  @discardableResult
  func admit(_ message: MessageDTO) -> Admission {
    guard coordinator != nil, let writer else { return .ignored }
    let previous = messages.last
    guard writer.append(message) else { return .ignored }
    let newItem = makeItem(for: message, previous: previous, next: nil)
    let shouldHandoff = previous.map {
      ChatMessageBakeState.incomingClusterContinues(from: $0, to: message)
    } ?? false
    writer.updateRenderState { state in
      var next = state
      if shouldHandoff, let previous {
        next = next.updatingItem(id: previous.id) { item in
          item.with(envelope: item.envelope.with(incomingAvatar: nil))
        }
      }
      return next.appendingItem(newItem)
    }
    let handoff: Admission.Handoff? = if shouldHandoff, let previous, let identity = newItem.envelope.incomingAvatar {
      Admission.Handoff(
        fromID: previous.id,
        toID: message.id,
        identity: identity
      )
    } else {
      nil
    }
    return Admission(inserted: true, handoff: handoff)
  }

  // MARK: - Message mutations

  /// Applies a status transition to a loaded message in place, so the
  /// bubble's status footer crossfades rather than restarting on a fresh
  /// item identity.
  func applyStatusUpdate(
    messageID: UUID,
    status: MessageStatus,
    roundTripTime: UInt32? = nil,
    userInitiated: Bool = false
  ) {
    writer?.applyStatusUpdate(
      messageID: messageID,
      status: status,
      roundTripTime: roundTripTime,
      userInitiated: userInitiated
    )
  }

  /// Queues a message for the coalesced DB-refresh reload cycle.
  func enqueueReload(messageID: UUID) {
    writer?.enqueueReload(messageID: messageID)
  }

  func enqueueReload(updatedMessageIDs: Set<UUID>) {
    writer?.enqueueReload(updatedMessageIDs: updatedMessageIDs)
  }

  /// Removes a message and rebakes remaining channel neighbors in one items update.
  func removeMessage(_ messageID: UUID) {
    guard let writer, let coordinator else { return }
    let messages = coordinator.messages
    guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
    let previous = index > 0 ? messages[index - 1] : nil
    let nextDTO = index + 1 < messages.count ? messages[index + 1] : nil
    let prevPrev = index > 1 ? messages[index - 2] : nil
    let nextNext = index + 2 < messages.count ? messages[index + 2] : nil
    writer.remove(messageID: messageID)
    writer.updateRenderState { state in
      var next = state.removingItem(id: messageID).with(
        totalFetchedCount: max(0, state.totalFetchedCount - 1)
      )
      if let previous, previous.isChannelMessage {
        next = next.updatingItem(id: previous.id) { _ in
          makeItem(for: previous, previous: prevPrev, next: nextDTO)
        }
      }
      if let nextDTO, nextDTO.isChannelMessage {
        next = next.updatingItem(id: nextDTO.id) { _ in
          makeItem(for: nextDTO, previous: previous, next: nextNext)
        }
      }
      return next
    }
  }

  /// Updates a loaded message in place and rebakes its row. No-ops when
  /// the message is not loaded.
  func updateMessage(id: UUID, _ mutation: (inout MessageDTO) -> Void) {
    guard let writer, messagesByID[id] != nil else { return }
    writer.update(messageID: id, mutation)
    rebakeRow(id)
  }
}
