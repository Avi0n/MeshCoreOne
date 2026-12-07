import Foundation
import MC1Services

extension ChatTimeline {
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
    let detachedArrival: Bool
    let handoff: Handoff?

    static let ignored = Admission(inserted: false, detachedArrival: false, handoff: nil)
    static let detachedArrival = Admission(inserted: false, detachedArrival: true, handoff: nil)
  }

  /// Admits a message into the open timeline: dedupes against the loaded
  /// window and appends the message and its baked render item in one call
  /// frame, so the row lands already carrying its preview fragment. Returns
  /// `.ignored` when the message was already present or the timeline is unbound,
  /// and `.detachedArrival` when viewing a historical slice detached from the live tail.
  @discardableResult
  func admit(_ message: MessageDTO) -> Admission {
    guard coordinator != nil, let writer else { return .ignored }
    if isBufferingTailArrivals {
      pendingTailArrivals.append(message)
    }
    if renderState.hasNewerMessages {
      return .detachedArrival
    }
    let previous = messages.last
    guard writer.append(message) else { return .ignored }
    let newItem = makeItem(for: message, previous: previous, next: nil)
    let shouldHandoff = previous.map {
      ChatMessageBakeState.incomingClusterContinues(from: $0, to: message)
    } ?? false
    let incomingCursor = MessagePageCursor(from: message)
    writer.updateRenderState { state in
      var next = state
      if shouldHandoff, let previous {
        next = next.updatingItem(id: previous.id) { item in
          item.with(envelope: item.envelope.with(incomingAvatar: nil))
        }
      }
      let nextNewest: MessagePageCursor? = if let existing = next.newestCursor {
        incomingCursor.isNewer(than: existing) ? incomingCursor : existing
      } else {
        incomingCursor
      }
      let nextOldest: MessagePageCursor? = next.oldestCursor ?? incomingCursor
      return next
        .appendingItem(newItem)
        .with(oldestCursor: .some(nextOldest), newestCursor: .some(nextNewest))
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
    return Admission(inserted: true, detachedArrival: false, handoff: handoff)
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
