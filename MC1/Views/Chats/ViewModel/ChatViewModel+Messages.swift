import MC1Services
import SwiftUI

extension ChatViewModel {
  // MARK: - Contacts

  /// Load all contacts for mention autocomplete
  func loadAllContacts(radioID: UUID) async {
    guard let dataStore else { return }

    incomingAvatarLoadGeneration += 1
    let generation = incomingAvatarLoadGeneration

    do {
      allContacts = try await dataStore.fetchContacts(radioID: radioID)
      contactNameSet = Set(allContacts.map(\.name))
      nicknamesByLoweredName = MessageBubbleConfiguration.buildNicknameLookup(from: allContacts)
    } catch {
      logger.warning("Failed to load contacts for mentions: \(error.localizedDescription)")
      return
    }

    guard case .channel = timeline.conversation else { return }
    guard !Task.isCancelled, generation == incomingAvatarLoadGeneration else { return }
    let contacts = allContacts
    let newMap = await incomingAvatarIdentitiesOffMain(from: contacts)
    guard !Task.isCancelled, generation == incomingAvatarLoadGeneration else { return }
    IncomingAvatarJPEGStore.replace(contacts: contacts, identities: Array(newMap.values))
    guard newMap != incomingAvatarIdentitiesByLoweredName else { return }
    incomingAvatarIdentitiesByLoweredName = newMap
    let didChange = patchIncomingAvatarRows(using: newMap)
    if !didChange, timeline.writer != nil {
      // Bump renderStateID so an in-flight applyRebuiltItems misses and
      // rebakeAll reads live senderTablesProvider().
      timeline.writer?.updateRenderState { $0 }
    }
  }

  /// Rewrites cluster-end identities after a channel contact-table change.
  @discardableResult
  private func patchIncomingAvatarRows(using map: [String: IncomingAvatarIdentity]) -> Bool {
    guard let writer = timeline.writer else { return false }
    var didChange = false
    for item in items where item.envelope.incomingAvatar != nil {
      let identity = IncomingAvatarIdentity.resolve(
        senderNodeName: timeline.messagesByID[item.id]?.senderNodeName,
        displayName: item.envelope.senderName,
        table: map
      )
      guard item.envelope.incomingAvatar != identity else { continue }
      writer.updateRenderItem(id: item.id) { item in
        item.with(envelope: item.envelope.with(incomingAvatar: identity))
      }
      didChange = true
    }
    return didChange
  }

  // MARK: - Messages

  /// Load messages for a contact: marks the conversation active, populates the
  /// coordinator, then clears unread state. Delegates the coordinator population
  /// to `primeInitialMessages(for:)`; the unread/badge/notify side effects here
  /// run only when that load succeeded.
  /// `populateMode` selects first-page replacement or an in-place window refresh; see `ChatPopulateMode`.
  func loadMessages(
    for contact: ContactDTO,
    populateMode: ChatPopulateMode,
    includingSortDate: Date? = nil,
    olderContextCount: Int = 0,
    maxWindowLimit: Int? = nil
  ) async {
    guard !Task.isCancelled else { return }
    let dataStore = dataStore
    let capturedCoordinator = syncCoordinator
    // Track active conversation for notification suppression
    notificationService?.setActiveConversation(contactID: contact.id)

    guard await primeInitialMessages(
      for: contact,
      populateMode: populateMode,
      includingSortDate: includingSortDate,
      olderContextCount: olderContextCount,
      maxWindowLimit: maxWindowLimit
    ), !Task.isCancelled else { return }

    // Clear unread count and mention badge, then notify UI to refresh chat list.
    // The messages already rendered, so a bookkeeping failure here is logged
    // rather than surfaced as a load error.
    do {
      try await dataStore?.clearUnreadCount(contactID: contact.id)
      guard !Task.isCancelled else { return }
      try await dataStore?.clearUnreadMentionCount(contactID: contact.id)
      guard !Task.isCancelled else { return }
      try await dataStore?.markFailedSendsSeen(contactID: contact.id)
    } catch {
      logger.warning("loadMessages: failed to clear unread counts - \(error.localizedDescription)")
    }
    if currentRadioIDProvider() == contact.radioID, syncCoordinator === capturedCoordinator {
      capturedCoordinator?.notifyConversationsChanged()
    }
    if let dataStore {
      await refreshReadStateBadge(dataStore: dataStore, radioID: contact.radioID)
    }
  }

  /// Populates the bound coordinator for `contact` and builds its render
  /// items — with no notification, unread-clearing, or badge side effects.
  /// Safe to run before navigation to warm the coordinator so the
  /// conversation renders populated on the first frame instead of popping in a
  /// frame after the push transition. `loadMessages` layers the open-time side
  /// effects on top.
  /// `populateMode` selects first-page replacement or an in-place window refresh; see `ChatPopulateMode`.
  @discardableResult
  func primeInitialMessages(
    for contact: ContactDTO,
    populateMode: ChatPopulateMode,
    includingSortDate: Date? = nil,
    olderContextCount: Int = 0,
    maxWindowLimit: Int? = nil
  ) async -> Bool {
    // Clear preview state only when switching away from a previously loaded
    // conversation. A fresh view model has nothing to clear, and its cells
    // may already be fetching previews for this same conversation (warm
    // coordinators render before the load task runs), so clearing here would
    // cancel those fetches mid-flight and strand their rows at `.loading`.
    let isConversationSwitch = currentChannel != nil
      || (currentContact != nil && currentContact?.id != contact.id)
    if isConversationSwitch {
      clearPreviewState()
      timeline.stageOpen(.dm(contact))
    }

    currentContact = contact
    currentChannel = nil

    isLoading = true
    // Dual-reset: this function is shared between passive load and user-initiated
    // retry paths, so both surfaces must clear at entry to avoid stale state.
    errorMessage = nil
    errorBannerMessage = nil

    let reactions = reactionServiceProvider().map {
      ChatTimeline.ReactionIndexing(service: $0, scope: .direct(contact))
    }

    let outcome = await timeline.open(
      .dm(contact),
      reactions: reactions,
      populateMode: populateMode,
      includingSortDate: includingSortDate,
      olderContextCount: olderContextCount,
      maxWindowLimit: maxWindowLimit
    )

    let didLoad: Bool
    switch outcome {
    case .loaded:
      didLoad = true
    case .cancelled, .unavailable:
      didLoad = false
    case let .failed(error):
      errorMessage = error.userFacingMessage
      didLoad = false
    }

    isLoading = false
    return didLoad
  }

  // MARK: - Sending

  /// Creates a pending DM for the service-owned send queue.
  /// Missing connection context returns false so the composer can restore the Draft.
  @discardableResult
  func sendMessage(text: String) async -> Bool {
    guard !text.isEmpty else { return true }
    guard let contact = currentContact,
          let queue = chatSendQueueServiceProvider() else {
      return false
    }

    errorMessage = nil

    do {
      let admission = try await queue.enqueueDirectMessage(text: text, to: contact) { message in
        self.appendMessageIfNew(message)
        self.schedulePrefetchForMessage(message, isChannelMessage: false)
        self.syncCoordinator?.notifyConversationsChanged()
      }
      if case let .enqueueFailed(message, error) = admission {
        await presentLocalEnqueueFailure(messageID: message.id, error: error)
      }
    } catch ChatSendQueueServiceError.notConnected {
      return false
    } catch {
      errorMessage = error.userFacingMessage
    }
    return true
  }
}

@concurrent
private func incomingAvatarIdentitiesOffMain(
  from contacts: [ContactDTO]
) async -> [String: IncomingAvatarIdentity] {
  MessageBubbleConfiguration.incomingAvatarIdentities(from: contacts)
}
