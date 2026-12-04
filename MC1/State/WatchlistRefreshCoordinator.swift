import Foundation
import MC1Services

@Observable
@MainActor
final class WatchlistRefreshCoordinator {
  struct Dependencies {
    let operations: @MainActor () -> Operations?
    let radioID: @MainActor () -> UUID?
    let selfPublicKey: @MainActor () -> Data?
    let connectionState: @MainActor () -> DeviceConnectionState
    let sessionIdentity: @MainActor () -> ObjectIdentifier?
    let connectionStates: @MainActor () -> AsyncStream<DeviceConnectionState>
  }

  typealias TimeoutHandler = @Sendable (Int) async -> Void
  typealias FloodFallbackHandler = @Sendable () async -> Void

  /// Remote calls for one Watchlist node, bound to the live connection's services.
  struct Operations {
    let savedPassword: @Sendable (ContactDTO) async -> String?
    let connectedSession: @Sendable (_ publicKeyPrefix: Data) async throws -> RemoteNodeSessionDTO?
    let createSession: @Sendable (ContactDTO) async throws -> RemoteNodeSessionDTO
    let logIn: @Sendable (
      _ sessionID: UUID,
      _ password: String,
      _ pathLength: UInt8,
      _ samePasswordExemption: Bool,
      _ onTimeoutKnown: @escaping TimeoutHandler
    ) async throws -> LoginResult
    let requestStatus: @Sendable (_ sessionID: UUID, _ onTimeoutKnown: @escaping TimeoutHandler) async throws -> StatusResponse
    let requestOwnerInfo: @Sendable (_ sessionID: UUID, _ onTimeoutKnown: @escaping TimeoutHandler) async throws -> OwnerInfoResponse
    let requestTelemetry: @Sendable (
      _ publicKey: Data,
      _ onTimeoutKnown: @escaping TimeoutHandler,
      _ onFloodFallback: @escaping FloodFallbackHandler
    ) async throws -> TelemetryResponse
    let attemptFloodFallback: @Sendable (
      _ contact: ContactDTO,
      _ rethrowIfUnavailable: any Error,
      _ operation: @escaping @Sendable () async throws -> LoginResult
    ) async throws -> LoginResult
  }

  struct Progress: Equatable {
    let completed: Int
    let total: Int
  }

  struct BatteryReading: Equatable {
    let millivolts: UInt16
    let savedAt: Date
  }

  enum RefreshPhase: Equatable {
    case checkingStatus
    case loggingInDirect
    case loggingInFlood
    case retryingViaFlood
    case fetchingStatus
    case fetchingFirmware
    case fetchingTelemetry
  }

  typealias FailureRecord = WatchlistFailureStore.Record

  struct PartialWarning: Equatable, Sendable {
    enum Missing: Equatable, Sendable {
      case battery
      case firmware
    }

    let missing: Missing
    let failedAt: Date
  }

  enum RefreshScope: Equatable {
    case skippingFailed
    case failedOnly
    case all
  }

  /// Repeaters below this `FIRMWARE_VER_LEVEL` never answer owner info.
  static let ownerInfoMinimumFirmwareLevel: UInt8 = 2
  private static let maxPostHandOffPreemptions = 1
  private static let publicKeyPrefixLength = 6

  private(set) var activeContactID: UUID?
  private(set) var activePhase: RefreshPhase?
  private(set) var phaseDeadline: Date?
  private(set) var progress: Progress?
  private(set) var failures: [UUID: FailureRecord] = [:]
  private(set) var partialWarnings: [UUID: PartialWarning] = [:]
  private(set) var batteryReadings: [UUID: BatteryReading] = [:]

  var failedContactIDs: Set<UUID> {
    Set(failures.keys)
  }

  var timedOutContactIDs: Set<UUID> {
    Set(failures.compactMap { $0.value.kind == .noReply ? $0.key : nil })
  }

  var isRefreshing: Bool {
    activeRun != nil
  }

  @ObservationIgnored private var store: PersistenceStore?
  @ObservationIgnored private var failureStore: WatchlistFailureStore?
  @ObservationIgnored private var loadedRadioID: UUID?
  @ObservationIgnored private var loadGeneration: UInt64 = 0
  @ObservationIgnored private var now: (@MainActor () -> Date)?
  @ObservationIgnored private var onContactsChanged: (@MainActor () -> Void)?
  @ObservationIgnored private var dependencies: Dependencies?
  private var activeRun: Run?
  @ObservationIgnored private var walkTask: Task<Void, Never>?
  @ObservationIgnored private var observation: Task<Void, Never>?
  @ObservationIgnored private var ownerInfoCheckedContactIDs: Set<UUID> = []

  func configure(
    store: PersistenceStore,
    failureStore: WatchlistFailureStore,
    now: @escaping @MainActor () -> Date,
    onContactsChanged: @escaping @MainActor () -> Void,
    dependencies: Dependencies
  ) {
    self.store = store
    self.failureStore = failureStore
    self.now = now
    self.onContactsChanged = onContactsChanged
    self.dependencies = dependencies
    startObserving()
  }

  func shutdown() {
    observation?.cancel()
    observation = nil
    if let runID = activeRun?.id {
      cancel(runID)
    }
    loadedRadioID = nil
    loadGeneration &+= 1
    if !failures.isEmpty {
      failures.removeAll()
    }
    if !partialWarnings.isEmpty {
      partialWarnings.removeAll()
    }
  }

  func refresh(_ contacts: [ContactDTO]) {
    refresh(contacts, scope: .all)
  }

  func refresh(_ contacts: [ContactDTO], scope: RefreshScope) {
    guard activeRun == nil else { return }
    guard let dependencies, dependencies.connectionState() == .ready else { return }
    guard let radioID = dependencies.radioID(),
          dependencies.operations() != nil,
          let identity = dependencies.sessionIdentity()
    else { return }

    syncFailures(for: radioID)
    let selfPublicKey = dependencies.selfPublicKey()
    let targets = contacts
      .filter { contact in
        guard contact.radioID == radioID,
              WatchlistDirectory.isEligible(contact, selfPublicKey: selfPublicKey) else { return false }
        return switch scope {
        case .skippingFailed: failures[contact.id] == nil
        case .failedOnly: failures[contact.id] != nil
        case .all: true
        }
      }
      .sorted(by: WatchlistDirectory.refreshOrder)
    guard !targets.isEmpty else { return }

    let run = Run(
      id: UUID(),
      scope: SessionScope(radioID: radioID, sessionIdentity: identity),
      targets: targets
    )
    activeRun = run
    progress = Progress(completed: 0, total: targets.count)
    walkTask = Task { await walk(run) }
  }

  func clearFailure(for contact: ContactDTO) {
    recordSuccess(for: contact.id, radioID: contact.radioID)
  }

  func clearPartialWarning(for contactID: UUID, missing: PartialWarning.Missing, radioID: UUID) {
    guard loadedRadioID == radioID, partialWarnings[contactID]?.missing == missing else { return }
    partialWarnings.removeValue(forKey: contactID)
  }

  func loadReadings(for contacts: [ContactDTO], radioID: UUID) async {
    loadGeneration &+= 1
    let generation = loadGeneration
    let isRadioChange = loadedRadioID != radioID
    loadedRadioID = radioID
    if isRadioChange, !partialWarnings.isEmpty {
      partialWarnings.removeAll()
    }
    let initial = failureStore?.load(radioID: radioID) ?? [:]
    if failures != initial {
      failures = initial
    }
    guard let store else { return }
    let repeaterKeys = contacts.compactMap {
      $0.typeRawValue == ContactType.repeater.rawValue ? $0.publicKey : nil
    }
    let companionKeys = contacts.compactMap {
      $0.typeRawValue == ContactType.chat.rawValue ? $0.publicKey : nil
    }
    let snapshots = await repeaterKeys.isEmpty
      ? [:]
      : (try? store.fetchLatestBatterySnapshots(nodePublicKeys: repeaterKeys)) ?? [:]
    let sessions = await repeaterKeys.isEmpty
      ? []
      : (try? store.fetchRemoteNodeSessions(radioID: radioID)) ?? []
    let telemetrySnapshots = await companionKeys.isEmpty
      ? [:]
      : (try? store.fetchLatestTelemetryBatterySnapshots(nodePublicKeys: companionKeys)) ?? [:]
    guard !Task.isCancelled, loadGeneration == generation, loadedRadioID == radioID else { return }

    var latestLoginByKey: [Data: Date] = [:]
    for session in sessions {
      guard let loginDate = session.lastConnectedDate else { continue }
      if let existing = latestLoginByKey[session.publicKey], existing >= loginDate { continue }
      latestLoginByKey[session.publicKey] = loginDate
    }

    let persisted = failureStore?.load(radioID: radioID) ?? [:]
    var updated = persisted
    var nextReadings = isRadioChange ? [:] : batteryReadings
    var nextWarnings = partialWarnings
    for contact in contacts {
      let reading: BatteryReading? = switch contact.typeRawValue {
      case ContactType.repeater.rawValue:
        snapshots[contact.publicKey].flatMap(BatteryReading.init(snapshot:))
      case ContactType.chat.rawValue:
        telemetrySnapshots[contact.publicKey].flatMap(BatteryReading.init(telemetrySnapshot:))
      default:
        nil
      }
      nextReadings[contact.id] = reading
      if let warning = nextWarnings[contact.id],
         warning.missing == .battery,
         let reading,
         reading.savedAt > warning.failedAt {
        nextWarnings.removeValue(forKey: contact.id)
      }
      guard let record = updated[contact.id] else { continue }
      let hasNewerReading = reading.map { $0.savedAt > record.failedAt } ?? false
      let hasNewerLogin = contact.typeRawValue == ContactType.repeater.rawValue
        && (latestLoginByKey[contact.publicKey].map { $0 > record.failedAt } ?? false)
      if hasNewerReading || hasNewerLogin {
        updated.removeValue(forKey: contact.id)
      }
    }
    if nextReadings != batteryReadings {
      batteryReadings = nextReadings
    }
    if nextWarnings != partialWarnings {
      partialWarnings = nextWarnings
    }
    if updated != persisted {
      failureStore?.save(updated, for: radioID)
    }
    if failures != updated {
      failures = updated
    }
  }

  /// A request already in flight finishes; no later repeater starts.
  func cancelRefresh() {
    if let runID = activeRun?.id {
      cancel(runID)
    }
  }

  private func startObserving() {
    observation?.cancel()
    guard let stream = dependencies?.connectionStates() else { return }
    observation = Task { [weak self] in
      for await state in stream {
        self?.handle(state)
      }
    }
  }

  private func currentScope(from dependencies: Dependencies) -> SessionScope? {
    guard let radioID = dependencies.radioID(),
          let sessionIdentity = dependencies.sessionIdentity()
    else { return nil }
    return SessionScope(radioID: radioID, sessionIdentity: sessionIdentity)
  }

  private func syncFailures(for radioID: UUID) {
    guard loadedRadioID != radioID else { return }
    loadedRadioID = radioID
    if !partialWarnings.isEmpty {
      partialWarnings.removeAll()
    }
    let persisted = failureStore?.load(radioID: radioID) ?? [:]
    if failures != persisted {
      failures = persisted
    }
  }

  private func recordPartialWarning(for contactID: UUID, missing: PartialWarning.Missing, radioID: UUID) {
    guard loadedRadioID == nil || loadedRadioID == radioID else { return }
    loadedRadioID = radioID
    partialWarnings[contactID] = PartialWarning(missing: missing, failedAt: now?() ?? .now)
  }

  private func recordFailure(for contactID: UUID, kind: FailureRecord.Kind, radioID: UUID) {
    let record = FailureRecord(kind: kind, failedAt: now?() ?? .now)
    var persisted = failureStore?.load(radioID: radioID) ?? (loadedRadioID == radioID ? failures : [:])
    persisted[contactID] = record
    failureStore?.save(persisted, for: radioID)
    if loadedRadioID == nil || loadedRadioID == radioID {
      loadedRadioID = radioID
      failures = persisted
    }
  }

  private func recordSuccess(for contactID: UUID, radioID: UUID) {
    var persisted = failureStore?.load(radioID: radioID) ?? (loadedRadioID == radioID ? failures : [:])
    if persisted.removeValue(forKey: contactID) != nil {
      failureStore?.save(persisted, for: radioID)
    }
    if loadedRadioID == radioID, failures[contactID] != nil {
      failures.removeValue(forKey: contactID)
    }
  }

  private func handle(_ state: DeviceConnectionState) {
    guard let dependencies else { return }
    if let radioID = dependencies.radioID(), radioID != loadedRadioID {
      syncFailures(for: radioID)
    }
    let current = currentScope(from: dependencies)
    guard let run = activeRun else { return }
    if state.isConnected, current == run.scope { return }
    cancel(run.id)
  }

  private func cancel(_ runID: UUID) {
    guard activeRun?.id == runID else { return }
    activeRun = nil
    activeContactID = nil
    activePhase = nil
    phaseDeadline = nil
    progress = nil
    walkTask?.cancel()
    walkTask = nil
  }

  private func walk(_ run: Run) async {
    var queue = run.targets.map { TargetState(contact: $0) }
    var completedCount = 0

    while !queue.isEmpty {
      guard owns(run) else { break }
      var state = queue.removeFirst()
      activeContactID = state.contact.id
      activePhase = nil
      phaseDeadline = nil
      progress = Progress(completed: completedCount, total: run.targets.count)
      if !state.hasAttempted {
        state.hasAttempted = true
      }

      let outcome: TargetOutcome = switch state.contact.typeRawValue {
      case ContactType.repeater.rawValue:
        await refreshRepeater(&state, in: run)
      case ContactType.chat.rawValue:
        await refreshCompanion(&state, in: run)
      default:
        .failed
      }
      guard owns(run) else { break }

      switch outcome {
      case .cancelled:
        queue.removeAll()
      case .succeeded:
        recordSuccess(for: state.contact.id, radioID: run.radioID)
        partialWarnings.removeValue(forKey: state.contact.id)
        completedCount += 1
      case let .partial(missing):
        recordSuccess(for: state.contact.id, radioID: run.radioID)
        recordPartialWarning(for: state.contact.id, missing: missing, radioID: run.radioID)
        completedCount += 1
      case .failed:
        partialWarnings.removeValue(forKey: state.contact.id)
        recordFailure(for: state.contact.id, kind: .other, radioID: run.radioID)
        completedCount += 1
      case .noReply:
        partialWarnings.removeValue(forKey: state.contact.id)
        recordFailure(for: state.contact.id, kind: .noReply, radioID: run.radioID)
        completedCount += 1
      case let .preempted(afterHandOff):
        if !afterHandOff {
          queue.append(state)
        } else if state.postHandOffPreemptions < Self.maxPostHandOffPreemptions {
          state.postHandOffPreemptions += 1
          queue.append(state)
        } else {
          completedCount += 1
        }
      }
    }

    if activeRun?.id == run.id {
      activeRun = nil
      activeContactID = nil
      activePhase = nil
      phaseDeadline = nil
      progress = nil
      walkTask = nil
    }
  }

  private func setPhase(_ phase: RefreshPhase?, for run: Run) {
    guard owns(run) else { return }
    phaseDeadline = nil
    activePhase = phase
  }

  private func makeTimeoutHandler(for run: Run, expectedPhases: RefreshPhase...) -> TimeoutHandler {
    { [weak self] seconds in
      await MainActor.run {
        guard let self, self.owns(run),
              let activePhase = self.activePhase,
              expectedPhases.contains(activePhase)
        else { return }
        let current = self.now?() ?? .now
        self.phaseDeadline = current.addingTimeInterval(TimeInterval(seconds))
      }
    }
  }

  private func refreshCompanion(_ state: inout TargetState, in run: Run) async -> TargetOutcome {
    let target = state.contact
    setPhase(.fetchingTelemetry, for: run)

    let response: TelemetryResponse
    do {
      response = try await operations(for: run).requestTelemetry(
        target.publicKey,
        makeTimeoutHandler(for: run, expectedPhases: .fetchingTelemetry, .retryingViaFlood),
        { [weak self] in
          await MainActor.run {
            guard let self, self.owns(run) else { return }
            self.setPhase(.retryingViaFlood, for: run)
          }
        }
      )
    } catch is CancellationError {
      return .cancelled
    } catch {
      guard owns(run) else { return .cancelled }
      if let afterHandOff = Self.preemption(from: error) {
        return .preempted(afterHandOff: afterHandOff)
      }
      return Self.isTimeout(error) ? .noReply : .failed
    }

    guard owns(run), let store else { return .cancelled }
    guard let reading = TelemetryReading.accepted(from: response, expectedPublicKey: target.publicKey) else {
      return .failed
    }

    let millivolts = NodeStatusSnapshotDTO.telemetryBatteryMillivolts(in: reading.entries)
    var savedAt: Date?
    if !reading.entries.isEmpty || reading.location != nil {
      do {
        let snapshot = try await store.recordWatchlistTelemetry(
          nodePublicKey: target.publicKey,
          telemetry: reading.entries.isEmpty ? nil : reading.entries,
          location: reading.location
        )
        savedAt = snapshot.timestamp
      } catch is CancellationError {
        return .cancelled
      } catch {
        return .failed
      }
      guard owns(run) else { return .cancelled }
    }

    guard let millivolts, let savedAt else {
      return .partial(.battery)
    }

    batteryReadings[target.id] = BatteryReading(millivolts: millivolts, savedAt: savedAt)
    return .succeeded
  }

  private func refreshRepeater(_ state: inout TargetState, in run: Run) async -> TargetOutcome {
    let target = state.contact

    if !state.statusDone {
      switch await ensureSessionAndStatus(&state, in: run) {
      case .ok:
        break
      case let .terminal(outcome):
        return outcome
      }
    }

    guard let sessionID = state.sessionID else {
      return state.statusTimedOut ? .noReply : .failed
    }

    if target.myNodeFirmwareVersion == nil || !ownerInfoCheckedContactIDs.contains(target.id) {
      do {
        state.firmwareAnswered = try await refreshFirmware(
          for: target,
          sessionID: sessionID,
          login: state.login,
          statusAnswered: state.statusAnswered,
          in: run
        )
      } catch is CancellationError {
        return .cancelled
      } catch {
        guard owns(run) else { return .cancelled }
        if let afterHandOff = Self.preemption(from: error) {
          return .preempted(afterHandOff: afterHandOff)
        }
        state.firmwareFailed = true
      }
    }

    if state.statusFailed, state.firmwareAnswered {
      return .partial(.battery)
    }
    if state.statusAnswered, state.firmwareFailed {
      return .partial(.firmware)
    }
    if state.statusFailed || state.firmwareFailed {
      return state.statusTimedOut && !state.statusAnswered ? .noReply : .failed
    }
    return .succeeded
  }

  private enum StepResult {
    case ok
    case terminal(TargetOutcome)
  }

  private func ensureSessionAndStatus(_ state: inout TargetState, in run: Run) async -> StepResult {
    let target = state.contact

    // Re-queue after a status preemption keeps the session ID and skips re-login.
    if let sessionID = state.sessionID, !state.needsRelogin {
      return await fetchStatus(for: target, sessionID: sessionID, state: &state, in: run)
    }

    do {
      var statusTimedOutBeforeRelogin = false
      if state.sessionID == nil,
         let connected = try await operations(for: run).connectedSession(Data(target.publicKey.prefix(Self.publicKeyPrefixLength))) {
        state.sessionID = connected.id
        do {
          try await performStatus(for: target, sessionID: connected.id, phase: .checkingStatus, in: run)
          state.statusAnswered = true
          state.statusDone = true
          return .ok
        } catch is CancellationError {
          return .terminal(.cancelled)
        } catch {
          guard owns(run) else { return .terminal(.cancelled) }
          if let afterHandOff = Self.preemption(from: error) {
            state.sessionID = nil
            return .terminal(.preempted(afterHandOff: afterHandOff))
          }
          guard Self.isTimeout(error) else {
            state.statusFailed = true
            state.statusDone = true
            return .ok
          }
          state.needsRelogin = true
          statusTimedOutBeforeRelogin = true
        }
      }

      let sessionID: UUID
      if let existingID = state.sessionID {
        sessionID = existingID
      } else {
        let created = try await operations(for: run).createSession(target)
        sessionID = created.id
        state.sessionID = sessionID
      }

      let password = try await operations(for: run).savedPassword(target) ?? ""
      let login = try await loginWithFloodFallback(
        target: target,
        sessionID: sessionID,
        password: password,
        skipDirectAttempt: statusTimedOutBeforeRelogin,
        in: run
      )
      guard owns(run) else { return .terminal(.cancelled) }
      state.login = login
      state.needsRelogin = false
      recordSuccess(for: target.id, radioID: run.radioID)
    } catch is CancellationError {
      return .terminal(.cancelled)
    } catch {
      guard owns(run) else { return .terminal(.cancelled) }
      if let afterHandOff = Self.preemption(from: error) {
        return .terminal(.preempted(afterHandOff: afterHandOff))
      }
      return .terminal(Self.isTimeout(error) ? .noReply : .failed)
    }

    guard let sessionID = state.sessionID else {
      return .terminal(.failed)
    }
    return await fetchStatus(for: target, sessionID: sessionID, state: &state, in: run)
  }

  private struct FloodFallbackUnavailableError: Error {}

  private func loginWithFloodFallback(
    target: ContactDTO,
    sessionID: UUID,
    password: String,
    skipDirectAttempt: Bool,
    in run: Run
  ) async throws -> LoginResult {
    let canAttemptFlood = target.outPathLength != PacketBuilder.floodPathSentinel
    var floodFallbackUnavailable = false

    if skipDirectAttempt, canAttemptFlood {
      do {
        return try await attemptFloodLogin(
          target: target,
          sessionID: sessionID,
          password: password,
          samePasswordExemption: false,
          rethrowIfUnavailable: FloodFallbackUnavailableError(),
          in: run
        )
      } catch is FloodFallbackUnavailableError {
        floodFallbackUnavailable = true
      }
    }

    do {
      let loginPhase: RefreshPhase = canAttemptFlood ? .loggingInDirect : .loggingInFlood
      setPhase(loginPhase, for: run)
      return try await operations(for: run).logIn(
        sessionID,
        password,
        target.outPathLength,
        false,
        makeTimeoutHandler(for: run, expectedPhases: loginPhase)
      )
    } catch where canAttemptFlood && !floodFallbackUnavailable && Self.isTimeout(error) {
      return try await attemptFloodLogin(
        target: target,
        sessionID: sessionID,
        password: password,
        samePasswordExemption: true,
        rethrowIfUnavailable: error,
        in: run
      )
    }
  }

  private func attemptFloodLogin(
    target: ContactDTO,
    sessionID: UUID,
    password: String,
    samePasswordExemption: Bool,
    rethrowIfUnavailable: any Error,
    in run: Run
  ) async throws -> LoginResult {
    try await operations(for: run).attemptFloodFallback(target, rethrowIfUnavailable) { [weak self] in
      let (ops, handler) = try await MainActor.run {
        guard let self else { throw CancellationError() }
        let operations = try self.operations(for: run)
        self.setPhase(.retryingViaFlood, for: run)
        return (operations, self.makeTimeoutHandler(for: run, expectedPhases: .retryingViaFlood))
      }
      return try await ops.logIn(sessionID, password, PacketBuilder.floodPathSentinel, samePasswordExemption, handler)
    }
  }

  private func fetchStatus(
    for target: ContactDTO,
    sessionID: UUID,
    state: inout TargetState,
    in run: Run
  ) async -> StepResult {
    do {
      try await performStatus(for: target, sessionID: sessionID, phase: .fetchingStatus, in: run)
      state.statusAnswered = true
      state.statusDone = true
      return .ok
    } catch is CancellationError {
      return .terminal(.cancelled)
    } catch {
      guard owns(run) else { return .terminal(.cancelled) }
      if let afterHandOff = Self.preemption(from: error) {
        return .terminal(.preempted(afterHandOff: afterHandOff))
      }
      state.statusFailed = true
      state.statusTimedOut = Self.isTimeout(error)
      state.statusDone = true
      return .ok
    }
  }

  private func performStatus(
    for target: ContactDTO,
    sessionID: UUID,
    phase: RefreshPhase,
    in run: Run
  ) async throws {
    setPhase(phase, for: run)
    let status = try await operations(for: run).requestStatus(
      sessionID,
      makeTimeoutHandler(for: run, expectedPhases: phase)
    )
    guard owns(run), let store else { throw CancellationError() }
    let metrics = NodeStatusMetrics(
      status: status,
      rxAirtimeSeconds: status.repeaterRxAirtimeSeconds,
      receiveErrors: status.receiveErrors
    )
    let snapshot = try await store.recordWatchlistStatus(nodePublicKey: target.publicKey, status: metrics)
    guard owns(run) else { throw CancellationError() }
    batteryReadings[target.id] = BatteryReading(snapshot: snapshot)
    recordSuccess(for: target.id, radioID: run.radioID)
    if partialWarnings[target.id]?.missing == .battery {
      partialWarnings.removeValue(forKey: target.id)
    }
  }

  private func refreshFirmware(
    for target: ContactDTO,
    sessionID: UUID,
    login: LoginResult?,
    statusAnswered: Bool,
    in run: Run
  ) async throws -> Bool {
    if let level = login?.firmwareLevel, level < Self.ownerInfoMinimumFirmwareLevel {
      try await recordMissingFirmware(for: target, in: run)
      ownerInfoCheckedContactIDs.insert(target.id)
      return false
    }
    let lacksOwnerInfo = (login != nil && login?.firmwareLevel == nil && (target.myNodeFirmwareVersion ?? "").isEmpty)
      || (login == nil && target.myNodeFirmwareVersion == "")
    let info: OwnerInfoResponse
    do {
      setPhase(.fetchingFirmware, for: run)
      info = try await operations(for: run).requestOwnerInfo(
        sessionID,
        makeTimeoutHandler(for: run, expectedPhases: .fetchingFirmware)
      )
    } catch let error where statusAnswered && Self.isTimeout(error) && lacksOwnerInfo {
      // A timeout after a status reply on legacy firmware means the repeater lacks owner info.
      try await recordMissingFirmware(for: target, in: run)
      ownerInfoCheckedContactIDs.insert(target.id)
      return false
    }
    guard owns(run), let store else { throw CancellationError() }
    _ = try await store.updateWatchlistFirmware(
      contactID: target.id,
      radioID: run.radioID,
      version: info.firmwareVersion
    )
    ownerInfoCheckedContactIDs.insert(target.id)
    recordSuccess(for: target.id, radioID: run.radioID)
    if partialWarnings[target.id]?.missing == .firmware {
      partialWarnings.removeValue(forKey: target.id)
    }
    onContactsChanged?()
    return true
  }

  /// Records a checked reading with no version, keeping any version already saved.
  private func recordMissingFirmware(for target: ContactDTO, in run: Run) async throws {
    guard target.myNodeFirmwareVersion == nil else { return }
    guard owns(run), let store else { throw CancellationError() }
    _ = try await store.updateWatchlistFirmware(contactID: target.id, radioID: run.radioID, version: "")
    onContactsChanged?()
  }

  /// Reads the live services before each call; a nil read means the run no longer owns them.
  private func operations(for run: Run) throws -> Operations {
    guard owns(run), let operations = dependencies?.operations() else { throw CancellationError() }
    return operations
  }

  private func owns(_ run: Run) -> Bool {
    guard activeRun?.id == run.id, let dependencies else { return false }
    return dependencies.connectionState().isConnected
      && currentScope(from: dependencies) == run.scope
  }

  private static func isTimeout(_ error: any Error) -> Bool {
    RemoteFloodFallback.isMeshTimeout(error)
  }

  private static func preemption(from error: any Error) -> Bool? {
    switch error {
    case let MeshCoreError.preempted(afterHandOff):
      afterHandOff
    case let RemoteNodeError.sessionError(.preempted(afterHandOff)):
      afterHandOff
    case let BinaryProtocolError.sessionError(.preempted(afterHandOff)):
      afterHandOff
    default:
      nil
    }
  }

  private enum TargetOutcome {
    case succeeded, failed, noReply, cancelled
    case partial(PartialWarning.Missing)
    case preempted(afterHandOff: Bool)
  }

  private struct TargetState {
    let contact: ContactDTO
    var hasAttempted = false
    var postHandOffPreemptions = 0
    var sessionID: UUID?
    var login: LoginResult?
    var needsRelogin = false
    var statusAnswered = false
    var statusFailed = false
    var statusDone = false
    var statusTimedOut = false
    var firmwareAnswered = false
    var firmwareFailed = false
  }

  private struct SessionScope: Equatable {
    let radioID: UUID
    let sessionIdentity: ObjectIdentifier
  }

  private struct Run {
    let id: UUID
    let scope: SessionScope
    let targets: [ContactDTO]

    var radioID: UUID {
      scope.radioID
    }
  }
}

extension WatchlistRefreshCoordinator.BatteryReading {
  init?(snapshot: NodeStatusSnapshotDTO) {
    guard let millivolts = snapshot.batteryMillivolts else { return nil }
    self.init(millivolts: millivolts, savedAt: snapshot.timestamp)
  }

  init?(telemetrySnapshot: NodeStatusSnapshotDTO) {
    guard let millivolts = telemetrySnapshot.telemetryBatteryMillivolts else { return nil }
    self.init(millivolts: millivolts, savedAt: telemetrySnapshot.timestamp)
  }
}
