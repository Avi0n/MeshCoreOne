import Foundation
import MC1Services
import os

private let messageRetentionLogger = Logger(subsystem: "com.mc1", category: "MessageRetention")

// MARK: - Message Retention

extension AppState {
  static let messageRetentionPruneCooldown: TimeInterval = 3600

  var currentMessageRetentionPeriod: MessageRetentionPeriod {
    MessageRetentionPeriod(
      storedRawValue: defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue)
    )
  }

  func cancelMessageRetentionPrune() {
    messageRetentionMutationGeneration &+= 1
    messageRetentionPruneTask?.cancel()
    messageRetentionPruneTask = nil
    messageRetentionPruneTaskID = nil
    isApplyingMessageRetention = false
  }

  func setMessageRetentionPeriod(_ period: MessageRetentionPeriod) {
    messageRetentionMutationGeneration &+= 1
    messageRetentionPruneTask?.cancel()
    defaults.set(period.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    isApplyingMessageRetention = false
  }

  /// Serializes a confirmed destructive retention change on `AppState` so navigating
  /// away from Settings cannot cancel the prune or commit an outdated preference.
  @discardableResult
  func applyMessageRetentionPeriod(
    _ period: MessageRetentionPeriod,
    now: Date = .now,
    systemOperations: NotificationService.SystemOperations = .live
  ) async throws -> MessageRetentionPruneResult {
    let priorTask = messageRetentionPruneTask
    priorTask?.cancel()
    messageRetentionMutationGeneration &+= 1
    let generation = messageRetentionMutationGeneration
    let taskID = UUID()
    isApplyingMessageRetention = true

    let applyTask = Task<Result<MessageRetentionPruneResult, Error>, Never> { @MainActor [weak self] in
      await priorTask?.value
      guard let self else { return .success(.empty) }
      defer {
        if generation == messageRetentionMutationGeneration {
          isApplyingMessageRetention = false
        }
        if messageRetentionPruneTaskID == taskID {
          messageRetentionPruneTask = nil
          messageRetentionPruneTaskID = nil
        }
      }

      guard generation == messageRetentionMutationGeneration else {
        return .success(.empty)
      }

      guard let cutoff = period.cutoffDate(relativeTo: now) else {
        defaults.set(period.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
        return .success(.empty)
      }

      let outcome = await pruneMessages(cutoff: cutoff)
      if outcome.error == nil, generation == messageRetentionMutationGeneration {
        defaults.set(period.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
        lastMessageRetentionPruneAt = now
        if outcome.committed.didDeleteAny {
          await handleMessagesPruned(outcome.committed, systemOperations: systemOperations)
        }
        return .success(outcome.committed)
      }

      if outcome.committed.didDeleteAny {
        await handleMessagesPruned(outcome.committed, systemOperations: systemOperations)
      }
      if let error = outcome.error {
        if error is CancellationError, generation != messageRetentionMutationGeneration {
          return .success(.empty)
        }
        messageRetentionLogger.error("Failed to apply message retention period: \(error.localizedDescription)")
        return .failure(error)
      }
      return .success(.empty)
    }

    messageRetentionPruneTaskID = taskID
    messageRetentionPruneTask = Task { _ = await applyTask.value }
    return try await applyTask.value.get()
  }

  @discardableResult
  func performMessageRetentionPrune(
    now: Date = .now,
    systemOperations: NotificationService.SystemOperations = .live
  ) -> Task<Void, Never>? {
    guard !isBackupImportActive,
          !isApplyingMessageRetention,
          messageRetentionPruneTask == nil else {
      return nil
    }

    let period = currentMessageRetentionPeriod
    guard let cutoff = period.cutoffDate(relativeTo: now) else { return nil }
    if let lastRun = lastMessageRetentionPruneAt,
       now.timeIntervalSince(lastRun) < Self.messageRetentionPruneCooldown {
      return nil
    }

    let generation = messageRetentionMutationGeneration
    let taskID = UUID()
    let task = Task(priority: .utility) { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if messageRetentionPruneTaskID == taskID {
          messageRetentionPruneTask = nil
          messageRetentionPruneTaskID = nil
        }
      }

      let outcome = await pruneMessages(cutoff: cutoff)
      if outcome.error == nil,
         !Task.isCancelled,
         generation == messageRetentionMutationGeneration,
         !isBackupImportActive {
        lastMessageRetentionPruneAt = now
      }
      if outcome.committed.didDeleteAny {
        await handleMessagesPruned(outcome.committed, systemOperations: systemOperations)
      }
      if let error = outcome.error, !(error is CancellationError) {
        messageRetentionLogger.warning("Background message retention prune failed: \(error.localizedDescription)")
      }
    }

    messageRetentionPruneTaskID = taskID
    messageRetentionPruneTask = task
    return task
  }

  func beginBackupImport() async {
    isBackupImportActive = true
    if !isApplyingMessageRetention {
      messageRetentionPruneTask?.cancel()
    }
    await messageRetentionPruneTask?.value
  }

  func endBackupImport() {
    isBackupImportActive = false
  }

  private func pruneMessages(
    cutoff: Date
  ) async -> (committed: MessageRetentionPruneResult, error: (any Error)?) {
    let committedResult = OSAllocatedUnfairLock(initialState: MessageRetentionPruneResult.empty)
    do {
      _ = try await connectionManager.persistenceStore.pruneMessagesOlderThan(cutoff) { batch in
        committedResult.withLock { $0.formMerge(batch) }
      }
      return (committedResult.withLock { $0 }, nil)
    } catch {
      return (committedResult.withLock { $0 }, error)
    }
  }

  func handleMessagesPruned(
    _ result: MessageRetentionPruneResult,
    systemOperations: NotificationService.SystemOperations = .live
  ) async {
    for conversationID in result.affectedConversationIDs {
      chatPrewarmRefresher?.cancel(for: conversationID)
      chatCoordinatorRegistry?.remove(for: conversationID)
    }

    lastMessagePruneScope = MessageRetentionPruneScope(result: result)
    messagesPrunedVersion += 1
    refreshConversations()

    let identifiers = await NotificationService.deliveredNotificationIdentifiers(
      forMessageIDs: result.deletedMessageIDs,
      systemOperations: systemOperations
    )
    if !identifiers.isEmpty {
      systemOperations.removeDeliveredNotifications(identifiers)
    }

    if let notificationService = services?.notificationService {
      notificationService.scheduleBadgeUpdate()
    } else if let activeRadioID = currentRadioID {
      let counts = await (try? connectionManager.persistenceStore.getTotalUnreadCounts(radioID: activeRadioID)) ?? (0, 0, 0)
      await NotificationService.updateAppIconBadge(
        unreadCounts: counts,
        notificationDefaults: defaults,
        systemOperations: systemOperations
      )
    } else {
      await NotificationService.updateAppIconBadge(
        unreadCounts: (0, 0, 0),
        notificationDefaults: defaults,
        systemOperations: systemOperations
      )
    }
  }
}
