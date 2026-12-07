import Foundation
import MC1Services
import os

/// Import flow state. Collapsing the five overlapping booleans the view
/// model used to carry into a single enum makes invalid combinations
/// (e.g. `isImporting && importResult != nil`) unrepresentable, and
/// separates the sheet-scoped error surface from the top-level alert.
enum ImportState {
  case idle
  case parsing
  case preview(AppBackupEnvelope)
  case importing
  case success(ImportResult)
  case failed(String)
  case cancelled
}

/// Export flow state. Single owner of the export lifecycle so the
/// `.fileExporter` binding can be a pure read of the current case and
/// `handleExportResult` is the only code that transitions state.
enum ExportState {
  case idle
  case exporting
  case pending(AppBackupViewModel.PendingExport)
  case success(AppBackupViewModel.ExportSuccessSummary)
}

@Observable
@MainActor
final class AppBackupViewModel {
  // MARK: - Nested types

  /// Snapshot of an in-flight export waiting for the system save picker to return.
  struct PendingExport {
    let id = UUID()
    let data: Data
    let manifest: BackupManifest
  }

  struct ExportSuccessSummary: Identifiable, Equatable {
    let id = UUID()
    let filename: String
    let byteCount: Int
    let manifest: BackupManifest
  }

  // MARK: - Export state

  var exportState: ExportState = .idle
  var errorMessage: String?

  var isExporting: Bool {
    if case .exporting = exportState { true } else { false }
  }

  var pendingExport: PendingExport? {
    if case let .pending(pending) = exportState { pending } else { nil }
  }

  var exportSummary: ExportSuccessSummary? {
    if case let .success(summary) = exportState { summary } else { nil }
  }

  // MARK: - Import state

  var importState: ImportState = .idle
  /// Latched to `true` the instant the user taps Cancel during an active import,
  /// so the UI can acknowledge the tap before the import task reaches a
  /// cancellation point and actually tears down.
  var isCancellingImport = false
  var keepMessagesForeverOnImport = true
  private(set) var expiredBackupMessageCount = 0
  private(set) var activeRetentionPeriodForBackupWarning: MessageRetentionPeriod = .forever
  private var parseTask: Task<Void, Never>?
  private var currentParseID: UUID?
  private var importTask: Task<Void, Never>?

  /// Computed view of the import flow. `.parsing` is treated as pre-sheet
  /// so the spinner in the import row is the only visible cue until a
  /// preview is ready; the sheet appears once state advances past parsing.
  var isImportSheetActive: Bool {
    switch importState {
    case .idle, .parsing: false
    case .preview, .importing, .success, .failed, .cancelled: true
    }
  }

  var isParsing: Bool {
    if case .parsing = importState { true } else { false }
  }

  var isImporting: Bool {
    if case .importing = importState { true } else { false }
  }

  var isCancelled: Bool {
    if case .cancelled = importState { true } else { false }
  }

  var previewEnvelope: AppBackupEnvelope? {
    if case let .preview(env) = importState { env } else { nil }
  }

  var importResult: ImportResult? {
    if case let .success(result) = importState { result } else { nil }
  }

  /// Error surfaced inside the import sheet (import-phase failure). Kept
  /// separate from `errorMessage`, which is reserved for top-level alerts
  /// shown when no sheet is active.
  var sheetErrorMessage: String? {
    if case let .failed(msg) = importState { msg } else { nil }
  }

  // MARK: - Dependencies

  private let connectionManager: ConnectionManager
  private let defaults: UserDefaults
  private let onImportRestoredData: (@MainActor () -> Void)?
  private let onChannelDraftSlotsAffected: (@MainActor ([UUID: Set<UInt8>]) -> Void)?
  private let onBeginBackupImport: (@MainActor () async -> Void)?
  private let onEndBackupImport: (@MainActor () -> Void)?
  private let backupService = AppBackupService()
  private let logger = Logger(subsystem: "com.mc1", category: "AppBackupViewModel")

  init(
    connectionManager: ConnectionManager,
    defaults: UserDefaults = .standard,
    onImportRestoredData: (@MainActor () -> Void)? = nil,
    onChannelDraftSlotsAffected: (@MainActor ([UUID: Set<UInt8>]) -> Void)? = nil,
    onBeginBackupImport: (@MainActor () async -> Void)? = nil,
    onEndBackupImport: (@MainActor () -> Void)? = nil
  ) {
    self.connectionManager = connectionManager
    self.defaults = defaults
    self.onImportRestoredData = onImportRestoredData
    self.onChannelDraftSlotsAffected = onChannelDraftSlotsAffected
    self.onBeginBackupImport = onBeginBackupImport
    self.onEndBackupImport = onEndBackupImport
  }

  // MARK: - Export

  func performExport() {
    guard case .idle = exportState else { return }
    exportState = .exporting
    errorMessage = nil

    Task {
      do {
        let result = try await backupService.export(
          persistenceStore: preferredPersistenceStore()
        )
        exportState = .pending(PendingExport(data: result.data, manifest: result.manifest))
      } catch {
        exportState = .idle
        errorMessage = error.userFacingMessage
        logger.error("Export failed: \(error.localizedDescription)")
      }
    }
  }

  func handleExportResult(_ result: Result<URL, Error>) {
    guard case let .pending(pending) = exportState else { return }

    switch result {
    case let .success(url):
      exportState = .success(ExportSuccessSummary(
        filename: url.lastPathComponent,
        byteCount: pending.data.count,
        manifest: pending.manifest
      ))
    case let .failure(error):
      exportState = .idle
      guard !isUserCancelled(error) else { return }
      errorMessage = error.userFacingMessage
    }
  }

  func dismissExportSuccess() {
    guard case .success = exportState else { return }
    exportState = .idle
  }

  // MARK: - Import

  func handleFileSelected(result: Result<URL, Error>) {
    switch result {
    case let .success(url):
      loadAndParseBackup(from: url)
    case let .failure(error):
      guard !isUserCancelled(error) else { return }
      errorMessage = error.userFacingMessage
    }
  }

  func loadAndParseBackup(from url: URL) {
    parseTask?.cancel()
    importState = .parsing
    let taskID = UUID()
    currentParseID = taskID
    let didAccessSecurityScope = url.startAccessingSecurityScopedResource()

    parseTask = Task.detached(priority: .userInitiated) { [weak self, url, didAccessSecurityScope] in
      defer {
        if didAccessSecurityScope {
          url.stopAccessingSecurityScopedResource()
        }
      }
      do {
        // .mappedIfSafe lets the OS page-cache the read rather than
        // copying the whole file into the heap.
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try Task.checkCancellation()
        let envelope = try parseBackup(data: data)
        try Task.checkCancellation()
        await self?.applyParseSuccess(envelope, for: taskID)
      } catch is CancellationError {
        // The new invocation owns importState; don't clobber it
        return
      } catch {
        await self?.applyParseFailure(error.userFacingMessage, for: taskID)
      }
    }
  }

  private func applyParseSuccess(_ envelope: AppBackupEnvelope, for taskID: UUID) {
    guard currentParseID == taskID else { return }
    presentPreview(envelope)
  }

  func presentPreview(_ envelope: AppBackupEnvelope, now: Date = .now) {
    let period = MessageRetentionPeriod(
      storedRawValue: defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue)
    )
    activeRetentionPeriodForBackupWarning = period
    keepMessagesForeverOnImport = true
    expiredBackupMessageCount = expiredMessageCount(in: envelope, for: period, now: now)
    importState = .preview(envelope)
    errorMessage = nil
  }

  private func expiredMessageCount(
    in envelope: AppBackupEnvelope,
    for period: MessageRetentionPeriod,
    now: Date
  ) -> Int {
    guard let cutoff = period.cutoffDate(relativeTo: now) else { return 0 }
    let expiredMessages = envelope.messages.count(where: {
      $0.reactionTargetMessageID == nil && $0.createdAt < cutoff
    })
    let expiredRoomMessages = envelope.roomMessages.count(where: { $0.createdAt < cutoff })
    return expiredMessages + expiredRoomMessages
  }

  /// Parse failure happens before the sheet opens, so surface via the top-level
  /// alert, not the in-sheet error view.
  private func applyParseFailure(_ message: String, for taskID: UUID) {
    guard currentParseID == taskID else { return }
    importState = .idle
    errorMessage = message
  }

  func performImport(now: Date = .now) {
    guard case let .preview(envelope) = importState else { return }
    // Re-check the connection at the commit point, not only via the disabled import row:
    // a foreground auto-reconnect can connect the radio while the user reads the preview.
    // Import runs in one store-actor turn. Per-operation saves leave no
    // foreign pending writes, so rollback can only discard this import.
    guard !connectionManager.connectionState.isConnected else {
      dismissImportSheet()
      return
    }
    let store = preferredPersistenceStore()
    nonisolated(unsafe) let targetDefaults = defaults
    let previewPeriod = activeRetentionPeriodForBackupWarning
    let previewExpiredCount = expiredBackupMessageCount
    let shouldSwitchToForever = previewExpiredCount > 0 && keepMessagesForeverOnImport
    isCancellingImport = false
    importState = .importing

    importTask = Task {
      await onBeginBackupImport?()
      defer {
        onEndBackupImport?()
        importTask = nil
      }
      guard !Task.isCancelled else {
        importState = .cancelled
        return
      }
      guard !connectionManager.connectionState.isConnected else {
        dismissImportSheet()
        return
      }
      let previousRetentionRawValue = defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue)
      let currentPeriod = MessageRetentionPeriod(storedRawValue: previousRetentionRawValue)
      if !shouldSwitchToForever,
         currentPeriod.isShorter(than: previewPeriod),
         expiredMessageCount(in: envelope, for: currentPeriod, now: now) > previewExpiredCount {
        presentPreview(envelope, now: now)
        return
      }
      if shouldSwitchToForever {
        defaults.set(
          MessageRetentionPeriod.forever.rawValue,
          forKey: AppStorageKey.messageRetentionDays.rawValue
        )
      }
      do {
        try Task.checkCancellation()
        let result = try await backupService.importBackup(
          envelope: envelope,
          into: store,
          defaults: targetDefaults
        )
        importState = .success(result)
        // Channel relocation during import can change which channel occupies a
        // slot; clear drafts for the affected slots before they are re-entered.
        if !result.channelSlotsAffectedByImport.isEmpty {
          onChannelDraftSlotsAffected?(result.channelSlotsAffectedByImport)
        }
        if result.hasRestoredChanges {
          // The import wrote directly to the persistence store, bypassing the
          // sync-path callbacks that normally bump contacts/conversations
          // versions. Fire the notifier so any mounted chat/contact tabs
          // reload their data rather than show the pre-restore snapshot.
          onImportRestoredData?()
          // SyncCoordinator caches blocked names at connect time; restored
          // BlockedChannelSender rows and blocked contacts would otherwise be
          // ignored by the incoming-message filter until reconnect.
          if let services = connectionManager.services,
             let radioID = connectionManager.lastConnectedRadioID {
            await services.syncCoordinator.refreshBlockedContactsCache(
              radioID: radioID,
              dataStore: services.dataStore
            )
          }
        }
      } catch is CancellationError {
        if shouldSwitchToForever {
          defaults.set(previousRetentionRawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
        }
        // Rollback is guaranteed by the `defer` in `importBackupDatabase`.
        // Surface a terminal cancelled state so the user sees that nothing
        // was changed instead of the sheet closing silently.
        importState = .cancelled
      } catch {
        if shouldSwitchToForever {
          defaults.set(previousRetentionRawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
        }
        importState = .failed(error.userFacingMessage)
        logger.error("Import failed: \(error.localizedDescription)")
      }
    }
  }

  func cancelImport() {
    guard !isCancellingImport else { return }
    isCancellingImport = true
    importTask?.cancel()
  }

  func dismissImportSheet() {
    parseTask?.cancel()
    parseTask = nil
    currentParseID = nil
    importState = .idle
    isCancellingImport = false
    keepMessagesForeverOnImport = true
    expiredBackupMessageCount = 0
    activeRetentionPeriodForBackupWarning = .forever
    errorMessage = nil
  }

  // MARK: - Export file name

  var defaultExportFilename: String {
    let timestamp = Date.now.formatted(
      .iso8601
        .year()
        .month()
        .day()
        .dateSeparator(.dash)
        .dateTimeSeparator(.space)
        .time(includingFractionalSeconds: false)
        .timeSeparator(.omitted)
    )
    return L10n.Settings.Settings.Backup.Export.defaultFilename(timestamp)
  }

  private func preferredPersistenceStore() -> PersistenceStore {
    connectionManager.persistenceStore
  }

  private func isUserCancelled(_ error: any Error) -> Bool {
    let nsError = error as NSError
    return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
  }
}
