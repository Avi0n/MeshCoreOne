import Foundation
import MC1Services

extension ChatTimeline {
  struct TailMergeResult {
    let merged: [MessageDTO]
    let added: [MessageDTO]
    let oldestCursor: MessagePageCursor?
    let newestCursor: MessagePageCursor?
  }

  // MARK: - Search Jump & Tail Recovery

  /// Ensures a target message from search is loaded and baked in an O(1) centered window.
  func jumpToMessageForSearch(id: UUID) async -> TimelineJumpOutcome {
    guard !Task.isCancelled else { return .cancelled }
    guard let coordinator, let writer, let conversation else { return .cancelled }
    if itemIndexByID[id] != nil { return .loaded }
    if messagesByID[id] != nil {
      return await awaitBakedItem(id: id, coordinator: coordinator, writer: writer) ? .loaded : .cancelled
    }

    let outcome = await open(
      conversation,
      reactions: nil,
      populateMode: .centered(messageID: id),
      pruneOffWindowCaches: true
    )

    switch outcome {
    case .loaded:
      guard !Task.isCancelled else { return .cancelled }
      let baked = await awaitBakedItem(id: id, coordinator: coordinator, writer: writer)
      if baked { return .loaded }
      return messagesByID[id] == nil ? .messageNotFound : .cancelled
    case .messageNotFound:
      return .messageNotFound
    case .cancelled:
      return .cancelled
    case .unavailable, .failed:
      return .failed
    }
  }

  /// Replaces a detached historical window with the live newest page and awaits its baked items.
  func returnToLiveTail(reactions: ReactionIndexing?) async -> ChatTimelinePopulator.Outcome {
    guard !Task.isCancelled else { return .cancelled }
    guard let coordinator, let writer, let conversation else { return .cancelled }
    let outcome = await open(
      conversation,
      reactions: reactions,
      populateMode: .replace,
      pruneOffWindowCaches: true
    )
    if case .loaded = outcome {
      await awaitBakedItems(coordinator: coordinator, writer: writer)
    }
    return outcome
  }

  /// Merges buffered tail arrivals into `existing` in canonical order, filtering hidden outgoing reactions and duplicates.
  static func mergeBufferedTailArrivals(
    into existing: [MessageDTO],
    buffered: [MessageDTO],
    isDM: Bool,
    bake: ChatMessageBakeState,
    oldestCursor: MessagePageCursor?,
    newestCursor: MessagePageCursor?
  ) -> TailMergeResult {
    let existingIDs = Set(existing.map(\.id))
    let visible = bake.filterOutgoingReactionMessages(buffered, isDM: isDM)
      .filter { !existingIDs.contains($0.id) }
      .sorted { MessagePageCursor(from: $0).isOlder(than: MessagePageCursor(from: $1)) }

    guard !visible.isEmpty else {
      return TailMergeResult(
        merged: existing,
        added: [],
        oldestCursor: oldestCursor,
        newestCursor: newestCursor
      )
    }

    var dedupedAdded: [MessageDTO] = []
    var seenIDs = existingIDs
    var resolvedOldest = oldestCursor
    var resolvedNewest = newestCursor

    for message in visible where seenIDs.insert(message.id).inserted {
      dedupedAdded.append(message)
      let cursor = MessagePageCursor(from: message)
      if let currentOldest = resolvedOldest {
        if cursor.isOlder(than: currentOldest) { resolvedOldest = cursor }
      } else {
        resolvedOldest = cursor
      }
      if let currentNewest = resolvedNewest {
        if cursor.isNewer(than: currentNewest) { resolvedNewest = cursor }
      } else {
        resolvedNewest = cursor
      }
    }

    return TailMergeResult(
      merged: existing + dedupedAdded,
      added: dedupedAdded,
      oldestCursor: resolvedOldest,
      newestCursor: resolvedNewest
    )
  }

  /// Awaits rendered items while draining any tail arrivals buffered during bake before clearing `hasNewerMessages`.
  func reattachLiveTailWhenBaked(
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter,
    isDM: Bool
  ) async -> [MessageDTO] {
    var drainedMessages: [MessageDTO] = []
    while true {
      await awaitBakedItems(coordinator: coordinator, writer: writer)
      guard !Task.isCancelled, self.writer === writer, writer.isCurrent else {
        return drainedMessages
      }
      guard !pendingTailArrivals.isEmpty else {
        isBufferingTailArrivals = false
        writer.updateRenderState { $0.with(hasNewerMessages: false) }
        return drainedMessages
      }

      let batch = pendingTailArrivals
      pendingTailArrivals.removeAll()
      let merged = Self.mergeBufferedTailArrivals(
        into: coordinator.messages,
        buffered: batch,
        isDM: isDM,
        bake: bake,
        oldestCursor: coordinator.renderState.oldestCursor,
        newestCursor: coordinator.renderState.newestCursor
      )
      guard !merged.added.isEmpty else { continue }

      await bake.precomputeOffMain(for: merged.added, envInputs: envInputs, priority: .userInitiated)
      guard !Task.isCancelled, self.writer === writer, writer.isCurrent else {
        return drainedMessages
      }

      let currentMerge = Self.mergeBufferedTailArrivals(
        into: coordinator.messages,
        buffered: merged.added,
        isDM: isDM,
        bake: bake,
        oldestCursor: coordinator.renderState.oldestCursor,
        newestCursor: coordinator.renderState.newestCursor
      )
      guard !currentMerge.added.isEmpty else { continue }

      let reordered = MessageDTO.reorderSameSenderClusters(currentMerge.merged)
      writer.replaceMessagesPreservingByID(reordered)
      writer.updateRenderState { current in
        current.with(
          oldestCursor: .some(currentMerge.oldestCursor),
          newestCursor: .some(currentMerge.newestCursor),
          totalFetchedCount: current.totalFetchedCount + currentMerge.added.count
        )
      }
      bake.bakeAll(
        messages: coordinator.messages,
        writer: writer,
        envInputs: envInputs,
        senderTables: senderTablesProvider(),
        postApply: postApply
      )
      drainedMessages.append(contentsOf: currentMerge.added)
    }
  }

  func awaitBakedItem(
    id: UUID,
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter,
    canContinue: @MainActor () -> Bool = { true }
  ) async -> Bool {
    await awaitBaked(
      coordinator: coordinator,
      writer: writer,
      canContinue: canContinue,
      hasWorkRemaining: { messagesByID[id] != nil },
      isReady: { itemIndexByID[id] != nil }
    )
  }

  func awaitBakedItems(
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter
  ) async {
    _ = await awaitBaked(
      coordinator: coordinator,
      writer: writer,
      canContinue: { true },
      hasWorkRemaining: { true },
      isReady: { itemsMatchLoadedMessages(coordinator) }
    )
  }

  private func awaitBaked(
    coordinator: ChatCoordinator,
    writer: ChatTimelineWriter,
    canContinue: @MainActor () -> Bool,
    hasWorkRemaining: @MainActor () -> Bool,
    isReady: @MainActor () -> Bool
  ) async -> Bool {
    while !Task.isCancelled,
          canContinue(),
          self.coordinator === coordinator,
          self.writer === writer,
          writer.isCurrent {
      if isReady() { return true }
      guard hasWorkRemaining() else { return false }
      let generation = coordinator.renderStateID
      await coordinator.buildItemsTask?.value
      guard canContinue() else { return false }
      if isReady() { return true }
      guard coordinator.renderStateID != generation else { return false }
    }
    return false
  }

  private func itemsMatchLoadedMessages(_ coordinator: ChatCoordinator) -> Bool {
    let loaded = coordinator.messages
    let rendered = coordinator.renderState.items
    guard rendered.count == loaded.count else { return false }
    guard let first = loaded.first, let last = loaded.last else { return true }
    let index = coordinator.renderState.itemIndexByID
    return index[first.id] != nil && index[last.id] != nil
  }
}
