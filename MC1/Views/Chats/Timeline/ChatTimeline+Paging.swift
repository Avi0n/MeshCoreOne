import Foundation
import MC1Services

extension ChatTimeline {
  private enum PageDirection {
    case older
    case newer
  }

  // MARK: - Populate

  /// Populates and bakes the first page, refreshes the loaded window, or loads a centered search window.
  /// Returns `.unavailable` when no writer or data store is available.
  func open(
    _ conversation: ChatConversationType,
    reactions: ReactionIndexing?,
    populateMode: ChatPopulateMode,
    includingSortDate: Date? = nil,
    pruneOffWindowCaches: Bool = false
  ) async -> ChatTimelinePopulator.Outcome {
    guard !Task.isCancelled else { return .cancelled }
    self.conversation = conversation
    let boundWriter = writer
    var outcome = ChatTimelinePopulator.Outcome.unavailable
    defer {
      if self.writer === boundWriter { completePopulate(outcome) }
    }
    guard let writer = boundWriter else { return outcome }
    let isCentered = if case .centered = populateMode { true } else { false }
    // A zero-unread interactive open already presents at the bottom.
    // Freeze its divider before Populate can see a newer unread count.
    if role == .interactive, !openAnchorState.hasUnread, !isCentered {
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
    let isDM = if case .dm = conversation { true } else { false }
    do {
      outcome = try await writer.performWindowOperation {
        try Task.checkCancellation()
        guard writer.isCurrent, self.writer === writer else { throw CancellationError() }
        let wasDetached = coordinator.renderState.hasNewerMessages
        let preserveDetachedUntilBaked = wasDetached
        let shouldBufferTailArrivals = wasDetached || isCentered
        if shouldBufferTailArrivals {
          isBufferingTailArrivals = true
          pendingTailArrivals.removeAll()
        }
        defer {
          isBufferingTailArrivals = false
          pendingTailArrivals.removeAll()
        }

        let strategy: ChatTimelinePopulator.WindowStrategy
        switch populateMode {
        case let .centered(messageID):
          strategy = .centered(messageID: messageID)
        case .replace, .refreshWindow:
          // Read the oldest date inside the lane so Populate preserves history
          // fetched by an earlier page operation; ignore detached historical slices.
          let refreshWindow = populateMode == .refreshWindow
            && !wasDetached
            && coordinator.conversationID == conversation.coordinatorID
            && coordinator.renderState.phase == .loaded
          let existingOldest: Date? = refreshWindow ? coordinator.messages.map(\.sortDate).min() : nil
          let anchorSortDate: Date? = [existingOldest, includingSortDate].compactMap(\.self).min()
          strategy = .live(anchorSortDate: anchorSortDate)
        }

        let result = await ChatTimelinePopulator.populate(
          conversation,
          writer: writer,
          dataStore: dataStoreProvider(),
          bake: bake,
          envInputs: envInputs,
          senderTables: senderTablesProvider,
          postApply: postApply,
          strategy: strategy,
          preserveDetachedUntilBaked: preserveDetachedUntilBaked,
          pruneOffWindowCaches: pruneOffWindowCaches || wasDetached,
          takePendingTailArrivals: {
            let drained = self.pendingTailArrivals
            self.pendingTailArrivals.removeAll()
            return drained
          },
          isCurrent: { self.writer === writer && self.coordinator === coordinator && writer.isCurrent }
        )

        if case .loaded = result.outcome {
          if isCentered || pruneOffWindowCaches || wasDetached {
            onWindowReplaced?(Set(coordinator.messages.map(\.id)))
          }
          if preserveDetachedUntilBaked, !result.hasMoreNewer {
            _ = await reattachLiveTailWhenBaked(
              coordinator: coordinator,
              writer: writer,
              isDM: isDM
            )
            guard !Task.isCancelled, self.writer === writer, writer.isCurrent else {
              return .cancelled
            }
          }
        }
        return result.outcome
      }
    } catch is CancellationError {
      outcome = .cancelled
    } catch {
      outcome = .failed(error)
    }
    if case .loaded = outcome,
       !coordinator.renderState.hasNewerMessages,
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

  // MARK: - Paging

  /// Loads the next older page for the open conversation, prepends it, and
  /// rebakes. Returns the newly loaded messages (reaction-filtered and
  /// deduplicated) for caller-side bookkeeping such as sender registration
  /// and reaction indexing; empty when skipped (already loading, end of
  /// history, or unbound). Fetch errors throw after the spinner retires.
  @discardableResult
  func loadOlder() async throws -> [MessageDTO] {
    try await loadPage(direction: .older)
  }

  /// Loads the next newer page for a detached conversation window, appends it, and rebakes.
  /// Re-attaches to the live tail (reconciling mid-fetch arrivals) when the newest message is reached.
  @discardableResult
  func loadNewer() async throws -> [MessageDTO] {
    try await loadPage(direction: .newer)
  }

  private func loadPage(direction: PageDirection) async throws -> [MessageDTO] {
    guard let coordinator, let writer, let conversation, let dataStore = dataStoreProvider() else { return [] }
    do {
      return try await writer.performWindowOperation {
        try Task.checkCancellation()
        guard self.writer === writer, writer.isCurrent else { return [] }
        guard canStartPageLoad(direction: direction, coordinator: coordinator) else { return [] }

        if direction == .newer {
          isBufferingTailArrivals = true
        }
        defer {
          if direction == .newer {
            isBufferingTailArrivals = false
            if !coordinator.renderState.hasNewerMessages {
              pendingTailArrivals.removeAll()
            }
          }
        }

        setPageLoading(true, direction: direction, writer: writer)

        do {
          guard let cursor = directionalCursor(direction: direction, coordinator: coordinator) else {
            retireMissingCursor(direction: direction, writer: writer)
            return []
          }

          let isDM = if case .dm = conversation { true } else { false }
          let page = try await fetchDirectionalPage(
            direction: direction,
            cursor: cursor,
            conversation: conversation,
            dataStore: dataStore
          )

          try Task.checkCancellation()
          guard self.writer === writer, writer.isCurrent else { throw CancellationError() }

          let unfilteredCount = page.messages.count
          let existingIDs = Set(coordinator.messages.map(\.id))
          let pageMessages = bake.filterOutgoingReactionMessages(page.messages, isDM: isDM)
            .filter { !existingIDs.contains($0.id) }

          await bake.precomputeOffMain(for: pageMessages, envInputs: envInputs, priority: .userInitiated)
          #if DEBUG
            await loadPageAfterPrecomputeHook?()
          #endif
          try Task.checkCancellation()
          guard self.writer === writer, writer.isCurrent else { throw CancellationError() }

          var returnedMessages = pageMessages
          var totalIncrement = unfilteredCount
          var nextOldest = coordinator.renderState.oldestCursor
          var nextNewest = coordinator.renderState.newestCursor

          switch direction {
          case .older:
            if let boundary = page.boundaryCursor { nextOldest = boundary }
            writer.prepend(pageMessages)
          case .newer:
            if let boundary = page.boundaryCursor { nextNewest = boundary }
            writer.appendBatch(pageMessages)

            if !page.hasMore {
              let drained = try await drainNewerPageArrivals(
                coordinator: coordinator,
                writer: writer,
                isDM: isDM,
                oldestCursor: &nextOldest,
                newestCursor: &nextNewest,
                totalIncrement: &totalIncrement
              )
              returnedMessages.append(contentsOf: drained)
            }
          }

          let reordered = MessageDTO.reorderSameSenderClusters(coordinator.messages)
          writer.replaceMessagesPreservingByID(reordered)

          // Retire the spinner and advance cursors before rebake so build sees the settled generation.
          commitPageRenderState(
            direction: direction,
            hasMoreOlder: page.hasMore,
            oldestCursor: nextOldest,
            newestCursor: nextNewest,
            totalIncrement: totalIncrement,
            writer: writer
          )

          bake.bakeAll(
            messages: coordinator.messages,
            writer: writer,
            envInputs: envInputs,
            senderTables: senderTablesProvider(),
            postApply: postApply
          )

          if direction == .newer, !page.hasMore {
            let residual = await reattachLiveTailWhenBaked(
              coordinator: coordinator,
              writer: writer,
              isDM: isDM
            )
            returnedMessages.append(contentsOf: residual)
          }
          return returnedMessages
        } catch is CancellationError {
          setPageLoading(false, direction: direction, writer: writer)
          return []
        } catch {
          setPageLoading(false, direction: direction, writer: writer)
          throw error
        }
      }
    } catch is CancellationError {
      return []
    } catch {
      throw error
    }
  }

  private func canStartPageLoad(direction: PageDirection, coordinator: ChatCoordinator) -> Bool {
    switch direction {
    case .older: !coordinator.renderState.isLoadingOlder && coordinator.renderState.hasMoreMessages
    case .newer: !coordinator.renderState.isLoadingNewer && coordinator.renderState.hasNewerMessages
    }
  }

  private func setPageLoading(_ isLoading: Bool, direction: PageDirection, writer: ChatTimelineWriter) {
    writer.updateRenderState { current in
      switch direction {
      case .older: current.with(isLoadingOlder: isLoading)
      case .newer: current.with(isLoadingNewer: isLoading)
      }
    }
  }

  private func directionalCursor(direction: PageDirection, coordinator: ChatCoordinator) -> MessagePageCursor? {
    switch direction {
    case .older:
      coordinator.renderState.oldestCursor ?? MessagePageCursor.boundaries(in: coordinator.messages).oldest
    case .newer:
      coordinator.renderState.newestCursor ?? MessagePageCursor.boundaries(in: coordinator.messages).newest
    }
  }

  private func retireMissingCursor(direction: PageDirection, writer: ChatTimelineWriter) {
    writer.updateRenderState { current in
      switch direction {
      case .older: current.with(hasMoreMessages: false, isLoadingOlder: false)
      case .newer: current.with(hasNewerMessages: false, isLoadingNewer: false)
      }
    }
  }

  private func fetchDirectionalPage(
    direction: PageDirection,
    cursor: MessagePageCursor,
    conversation: ChatConversationType,
    dataStore: DataStore
  ) async throws -> MessageCursorPage {
    let page: MessageCursorPage = switch (conversation, direction) {
    case let (.dm(contact), .older):
      try await dataStore.fetchMessagesOlderThan(
        cursor: cursor,
        radioID: contact.radioID,
        contactID: contact.id,
        limit: ChatCoordinator.pageSize
      )
    case let (.dm(contact), .newer):
      try await dataStore.fetchMessagesNewerThan(
        cursor: cursor,
        radioID: contact.radioID,
        contactID: contact.id,
        limit: ChatCoordinator.pageSize
      )
    case let (.channel(channel), .older):
      try await dataStore.fetchMessagesOlderThan(
        cursor: cursor,
        radioID: channel.radioID,
        channelIndex: channel.index,
        limit: ChatCoordinator.pageSize
      )
    case let (.channel(channel), .newer):
      try await dataStore.fetchMessagesNewerThan(
        cursor: cursor,
        radioID: channel.radioID,
        channelIndex: channel.index,
        limit: ChatCoordinator.pageSize
      )
    }

    #if DEBUG
      switch direction {
      case .older:
        await loadOlderInterleaveHook?()
        if let error = loadOlderTestError { throw error }
      case .newer:
        await loadNewerInterleaveHook?()
        if let error = loadNewerTestError { throw error }
      }
    #endif
    return page
  }

  private func drainNewerPageArrivals(
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter,
    isDM: Bool,
    oldestCursor: inout MessagePageCursor?,
    newestCursor: inout MessagePageCursor?,
    totalIncrement: inout Int
  ) async throws -> [MessageDTO] {
    var drained: [MessageDTO] = []
    while !pendingTailArrivals.isEmpty {
      let batch = pendingTailArrivals
      pendingTailArrivals.removeAll()
      let merged = Self.mergeBufferedTailArrivals(
        into: coordinator.messages,
        buffered: batch,
        isDM: isDM,
        bake: bake,
        oldestCursor: oldestCursor,
        newestCursor: newestCursor
      )
      oldestCursor = merged.oldestCursor
      newestCursor = merged.newestCursor
      totalIncrement += merged.added.count
      guard !merged.added.isEmpty else { continue }
      await bake.precomputeOffMain(for: merged.added, envInputs: envInputs, priority: .userInitiated)
      try Task.checkCancellation()
      guard self.writer === writer, writer.isCurrent else { throw CancellationError() }
      writer.appendBatch(merged.added)
      drained.append(contentsOf: merged.added)
    }
    return drained
  }

  private func commitPageRenderState(
    direction: PageDirection,
    hasMoreOlder: Bool,
    oldestCursor: MessagePageCursor?,
    newestCursor: MessagePageCursor?,
    totalIncrement: Int,
    writer: ChatTimelineWriter
  ) {
    writer.updateRenderState { current in
      switch direction {
      case .older:
        current.with(
          hasMoreMessages: hasMoreOlder,
          isLoadingOlder: false,
          oldestCursor: .some(oldestCursor),
          totalFetchedCount: current.totalFetchedCount + totalIncrement
        )
      case .newer:
        current.with(
          isLoadingNewer: false,
          oldestCursor: .some(oldestCursor),
          newestCursor: .some(newestCursor),
          totalFetchedCount: current.totalFetchedCount + totalIncrement
        )
      }
    }
  }
}
