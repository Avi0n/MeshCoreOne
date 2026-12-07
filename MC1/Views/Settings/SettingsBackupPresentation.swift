import Foundation
import MC1Services
import Observation

@Observable
@MainActor
final class SettingsBackupPresentation {
  struct Scope: Equatable {
    let selectedTab: Int
    let root: SettingsDetail?
    let presentationRevision: Int
  }

  let rootRevision: Int
  let viewModel: AppBackupViewModel
  private(set) var exportConfirmationRequestID: UUID?
  private(set) var showExportConfirmation = false
  private(set) var dismissedExportRequestID: UUID?
  var showFileImporter = false

  init(
    rootRevision: Int,
    connectionManager: ConnectionManager,
    defaults: UserDefaults = .standard,
    onImportRestoredData: @escaping @MainActor () -> Void,
    onChannelDraftSlotsAffected: @escaping @MainActor ([UUID: Set<UInt8>]) -> Void,
    onBeginBackupImport: (@MainActor () async -> Void)? = nil,
    onEndBackupImport: (@MainActor () -> Void)? = nil
  ) {
    self.rootRevision = rootRevision
    viewModel = AppBackupViewModel(
      connectionManager: connectionManager,
      defaults: defaults,
      onImportRestoredData: onImportRestoredData,
      onChannelDraftSlotsAffected: onChannelDraftSlotsAffected,
      onBeginBackupImport: onBeginBackupImport,
      onEndBackupImport: onEndBackupImport
    )
  }

  func requestExportConfirmation(in scope: Scope) {
    guard admits(scope) else { return }
    exportConfirmationRequestID = UUID()
    showExportConfirmation = true
  }

  func setExportConfirmationPresented(_ proposed: Bool, requestID: UUID) {
    guard exportConfirmationRequestID == requestID else { return }
    // The system's false write can precede the action that consumes this request.
    showExportConfirmation = proposed
  }

  func cancelExportConfirmation(requestID: UUID) {
    guard exportConfirmationRequestID == requestID else { return }
    finishExportConfirmation()
  }

  func confirmExport(requestID: UUID, in scope: Scope) {
    guard exportConfirmationRequestID == requestID, admits(scope) else { return }
    finishExportConfirmation()
    viewModel.performExport()
  }

  func requestFileImporter(in scope: Scope) {
    guard admits(scope) else { return }
    showFileImporter = true
  }

  func handleFileSelected(_ result: Result<URL, Error>, in scope: Scope) {
    if case .success = result, !admits(scope) { return }
    viewModel.handleFileSelected(result: result)
  }

  func isExporterPresented(for requestID: UUID) -> Bool {
    viewModel.pendingExport?.id == requestID && dismissedExportRequestID != requestID
  }

  func setExporterPresented(_ proposed: Bool, requestID: UUID) {
    guard !proposed, viewModel.pendingExport?.id == requestID else { return }
    // SwiftUI writes false before invoking fileExporter's onCompletion closure.
    dismissedExportRequestID = requestID
  }

  func handleExportResult(_ result: Result<URL, Error>, requestID: UUID) {
    guard viewModel.pendingExport?.id == requestID else { return }
    if dismissedExportRequestID == requestID {
      dismissedExportRequestID = nil
    }
    viewModel.handleExportResult(result)
  }

  private func admits(_ scope: Scope) -> Bool {
    scope.selectedTab == AppTab.settings.rawValue
      && scope.root == .backup
      && scope.presentationRevision == rootRevision
  }

  private func finishExportConfirmation() {
    showExportConfirmation = false
    exportConfirmationRequestID = nil
  }
}
