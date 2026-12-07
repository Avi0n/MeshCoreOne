import Foundation

/// Route-matched consumption of a pending reaction-scroll request.
enum ChatScrollRequestDelivery {
  /// Pages and bakes the target before consuming its request. A replaced or
  /// cancelled request cannot scroll a conversation after an await.
  @MainActor
  static func takeIfHonorable(
    from navigation: NavigationCoordinator,
    kind: ChatRoute.Kind,
    conversationID: UUID,
    canHonor: Bool,
    timeline: ChatTimeline,
    loadTargetByID: (@MainActor (UUID) async -> TimelineJumpOutcome)? = nil,
    loadOlder: @MainActor () async -> Void
  ) async -> UUID? {
    await takeRequestIfHonorable(
      from: navigation,
      kind: kind,
      conversationID: conversationID,
      canHonor: canHonor,
      timeline: timeline,
      loadTargetByID: loadTargetByID,
      loadOlder: loadOlder
    )?.messageID
  }

  @MainActor
  static func takeRequestIfHonorable(
    from navigation: NavigationCoordinator,
    kind: ChatRoute.Kind,
    conversationID: UUID,
    canHonor: Bool,
    timeline: ChatTimeline,
    loadTargetByID: (@MainActor (UUID) async -> TimelineJumpOutcome)? = nil,
    loadOlder: @MainActor () async -> Void
  ) async -> PendingScrollTarget? {
    guard canHonor,
          let request = navigation.pendingScrollTarget,
          request.matches(kind: kind, conversationID: conversationID),
          let coordinator = timeline.coordinator,
          let writer = timeline.writer else { return nil }

    func isCurrent() -> Bool {
      !Task.isCancelled
        && navigation.pendingScrollTarget?.requestID == request.requestID
        && timeline.coordinator === coordinator
        && timeline.writer === writer
        && writer.isCurrent
    }

    var attemptedCenteredLoad = false

    while isCurrent() {
      if timeline.itemIndexByID[request.messageID] != nil {
        return navigation.takePendingScrollTargetRequest(
          matchingKind: kind,
          conversationID: conversationID
        )
      }

      if timeline.messagesByID[request.messageID] != nil {
        let baked = await timeline.awaitBakedItem(
          id: request.messageID,
          coordinator: coordinator,
          writer: writer,
          canContinue: isCurrent
        )
        guard isCurrent() else { return nil }
        if baked || timeline.messagesByID[request.messageID] == nil {
          continue
        }
        return nil
      }

      let shouldUseCenteredLoad = request.deliveryMode == .centeredWindow || timeline.renderState.hasNewerMessages
      if !attemptedCenteredLoad,
         shouldUseCenteredLoad,
         let loadTargetByID {
        attemptedCenteredLoad = true
        let outcome = await loadTargetByID(request.messageID)
        guard isCurrent() else { return nil }
        switch outcome {
        case .loaded:
          continue
        case .messageNotFound, .failed:
          _ = navigation.takePendingScrollTargetRequest(
            matchingKind: kind,
            conversationID: conversationID
          )
          return nil
        case .cancelled:
          return nil
        }
      }

      if attemptedCenteredLoad {
        _ = navigation.takePendingScrollTargetRequest(
          matchingKind: kind,
          conversationID: conversationID
        )
        return nil
      }

      guard timeline.renderState.hasMoreMessages else {
        _ = navigation.takePendingScrollTargetRequest(
          matchingKind: kind,
          conversationID: conversationID
        )
        return nil
      }

      // Hidden reaction rows still advance the persisted paging offset.
      let fetchedCount = timeline.renderState.totalFetchedCount
      await loadOlder()
      guard isCurrent() else { return nil }
      let targetPresent = timeline.itemIndexByID[request.messageID] != nil
        || timeline.messagesByID[request.messageID] != nil
      if timeline.renderState.totalFetchedCount > fetchedCount
        || !timeline.renderState.hasMoreMessages
        || targetPresent {
        continue
      }

      // This page made no progress, the target is still absent, and history
      // remains. Wait for a later page or for that id to be indexed.
      await coordinator.waitForHonorableScrollRender(messageID: request.messageID)
      guard isCurrent() else { return nil }
    }
    return nil
  }
}
