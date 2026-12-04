import Foundation
import MeshCore
import os

extension ConnectionManager {
  public func importIdentity(_ key: Data) async throws {
    guard let source = installedLink else { throw ConnectionError.notConnected }
    guard source.target.method != nil else { throw MeshCoreError.featureDisabled }
    do {
      _ = try await importIdentity(
        key,
        expectedServices: source.services,
        deviceID: source.device.id,
        deferToConfigImport: false
      )
    } catch is CancellationError where !Task.isCancelled {
      throw ConnectionError.notConnected
    }
  }

  func importIdentity(
    _ key: Data,
    expectedServices: ServiceContainer,
    deviceID: UUID,
    deferToConfigImport: Bool = true
  ) async throws -> UUID? {
    try Task.checkCancellation()
    guard key.count == ProtocolLimits.privateKeySize else { throw ConnectionError.notConnected }
    guard let source = installedLink, source.services === expectedServices, source.device.id == deviceID,
          let request = desiredRequest, owns(source) else { throw CancellationError() }
    #if DEBUG
      await testIdentityBeforeAdmission?()
    #endif
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let acknowledged = OSAllocatedUnfairLock(initialState: false)
    var pendingDisconnect: (barrier: ConnectionRetirement, receipt: ConnectionLossReceipt)?
    let job = enqueueMetadata { store in
      try await self.performIdentityImport(
        key, source: source, request: request, store: store,
        deferToConfigImport: deferToConfigImport,
        cancelled: { cancelled.withLock { $0 } }, acknowledged: acknowledged,
        recordDisconnect: { pendingDisconnect = $0 }
      )
    }
    do {
      let result = try await withTaskCancellationHandler {
        try await job.value
      } onCancel: {
        cancelled.withLock { $0 = true }
      }
      let completion: @Sendable () async throws -> Void = { [weak self] in
        guard let self else { throw CancellationError() }
        _ = try await self.completeImportedIdentity(
          request, attempt: result.attempt, resource: result.resource, prepared: result.prepared
        )
      }
      let deferred = if deferToConfigImport {
        await source.services.nodeConfigService.adoptImportRuntime(
          session: result.resource.session, settingsService: result.prepared.services.settingsService,
          channelService: result.prepared.services.channelService,
          syncCoordinator: result.prepared.services.syncCoordinator,
          contactRadio: result.prepared.services.contactService, onImportFinished: completion
        )
      } else {
        false
      }
      if deferred {
        try requireAttemptOwnership(request, result.attempt)
        try result.resource.binding.checkActive()
      } else {
        try await completion()
        try Task.checkCancellation()
      }
      return result.prepared.device.radioID
    } catch {
      if let operation = pendingDisconnect {
        let metadata = metadataCommitTask
        await operation.barrier.value
        await metadata?.value
        if isCurrent(operation.receipt) { await onConnectionLost?(operation.receipt) }
      }
      if deferToConfigImport, acknowledged.withLock({ $0 }) { throw ConfigIdentityImportFailure(underlying: error) }
      throw error
    }
  }

  private func performIdentityImport(
    _ key: Data, source: ConnectionLink, request: ConnectionRequest, store: PersistenceStore,
    deferToConfigImport: Bool,
    cancelled: @escaping @Sendable () -> Bool, acknowledged: OSAllocatedUnfairLock<Bool>,
    recordDisconnect: @MainActor ((barrier: ConnectionRetirement, receipt: ConnectionLossReceipt)) -> Void
  ) async throws -> (attempt: ConnectionAttempt, resource: ConnectionResource, prepared: PreparedConnection) {
    guard owns(source), !cancelled(), let method = source.target.method else { throw CancellationError() }
    if !deferToConfigImport {
      guard await source.services.nodeConfigService.tryRetirePublicAdmissionForStandaloneImport() else {
        throw ConnectionError.notConnected
      }
      if !owns(source) || cancelled() {
        if owns(source) {
          await source.services.nodeConfigService.restorePublicAdmissionForStandaloneImport()
        }
        throw CancellationError()
      }
    }
    let repeatRanges = allowedRepeatFreqRanges
    let attempt = ConnectionAttempt(target: source.target)
    attempt.identity = ConnectionDeviceIdentity(source.device)
    installAttempt(attempt, on: request, ownedByAdmissionWorker: true)
    let settings = source.services.settingsService
    let receipt = IdentityImportReceipt(device: source.device, method: method)
    transition(source, to: .connected)
    stopWiFiHeartbeat()
    cancelResyncLoop()
    cancelChannelRetry()
    settings.radioWiFiBinding.state.closeAdmission()
    do {
      if deferToConfigImport {
        await source.services.nodeConfigService.retirePublicAdmission()
      }
      source.services.chatSendQueueService.beginRetirement()
      try await source.resource.session.prepareForIdentityImport()
      await source.resource.cancelUnsubmittedWrites()
      await settings.retireRadioWiFiOperations()
      source.listenerRepairWorker?.cancel()
      await source.services.prepareForIdentityImport()
      _ = await source.listenerRepairWorker?.value
      try requireAttemptOwnership(request, attempt)
      guard !cancelled() else { throw CancellationError() }
      guard try await validateIdentitySource(receipt, selfInfo: nil, store: store) != nil else {
        throw IdentityReceiptFailure.staleSource
      }
      try requireAttemptOwnership(request, attempt)
      guard !cancelled() else { throw CancellationError() }
      pendingIdentityReconciliations[source.device.id] = receipt
      let info = try await source.resource.session.importPrivateKeyForReconnection(
        key, binding: source.resource.binding, onAcknowledged: { acknowledged.withLock { $0 = true } }
      )
      pendingIdentityReconciliations[source.device.id]?.publicKey = info.publicKey
      attempt.identity.publicKey = info.publicKey
      #if DEBUG
        await testIdentityBeforeCommit?()
      #endif
      let device = try await reconcileImportedIdentity(
        receipt: receipt, selfInfo: info, request: request, attempt: attempt, store: store, cancelled: cancelled
      )
      attempt.identity = ConnectionDeviceIdentity(device)
      return try await rebuildImportedIdentity(
        request, attempt: attempt, previousResource: source.resource, device: device,
        info: info, retainedSource: source, repeatRanges: repeatRanges, cancelled: cancelled
      )
    } catch {
      let failure = settleIdentityImportFailure(error, receipt: receipt, preservingEarlierReceipt: false)
      if request.removedIdentities.contains(where: { $0.matches(receipt.originalIdentity) }) { consumeIdentityReceipt(receipt) }
      if owns(request), request.attempt === attempt || request.attempt == nil {
        let sourceWasInstalled = installedLink === source
        recordDisconnect(beginDisconnect(reason: .identityImportFailed))
        if !sourceWasInstalled {
          await source.resource.retire(closePhysical: true)
          await source.services.tearDown()
        }
      } else {
        if installedLink === source { detachPublication(phase: .disconnected) }
        await source.resource.retire(closePhysical: true)
        await source.services.tearDown()
        await retireCandidate(request, attempt: attempt, closePhysical: true)
      }
      if let unresolved = pendingIdentityReconciliations[source.device.id], unresolved.publicKey == nil {
        throw IdentityImportRecoveryRequired(recovery: unresolved.recovery(currentRequestID: connectionRequestID))
      }
      throw failure
    }
  }

  func settleIdentityImportFailure(
    _ error: any Error, receipt: IdentityImportReceipt, preservingEarlierReceipt: Bool
  ) -> any Error {
    guard let failure = error as? IdentityImportReconnectionError else { return identityFailureForPresentation(error) }
    if !preservingEarlierReceipt, pendingIdentityReconciliations[receipt.originalDeviceID]?.receiptID == receipt.receiptID {
      pendingIdentityReconciliations[receipt.originalDeviceID] = nil
    }
    switch failure {
    case .uncertainResponseHistory: return ConnectionError.notConnected
    case let .rejected(underlying): return underlying
    }
  }
}
