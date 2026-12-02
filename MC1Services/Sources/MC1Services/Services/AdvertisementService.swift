import Foundation
import MeshCore
import os

// MARK: - Advertisement Errors

public enum AdvertisementError: Error, Sendable {
  case notConnected
  case sendFailed
  case invalidResponse
  case sessionError(MeshCoreError)
}

extension AdvertisementError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .notConnected: "Not connected to device."
    case .sendFailed: "Failed to send advertisement."
    case .invalidResponse: "Invalid response from device."
    case let .sessionError(e): e.localizedDescription
    }
  }
}

// MARK: - Advert Contact Sync Outcome

/// Result of one advert-driven contact delta exchange.
///
/// `busy` is not `failed`: a collision with another sync never reaches the
/// radio, so it must not spend the failure budget that drops drained keys.
/// `notReady` is permanent until a full contact fetch succeeds: neither requeue
/// nor spend the failure budget.
public enum AdvertContactSyncOutcome: Sendable {
  case synced
  case busy
  case failed
  case notReady
}

// MARK: - Advertisement Service

/// Service for managing device advertisements and discovery.
/// Handles sending self-advertisements and processing incoming adverts via MeshCore events.
public actor AdvertisementService {
  // MARK: - Properties

  let logger = PersistentLogger(subsystem: "com.mc1", category: "Advertisement")

  /// End-to-end Discover trace (Logger category `discover-trace`).
  let discoverTrace = PersistentLogger(subsystem: "com.mc1", category: "discover-trace")

  let session: any AdvertisingSessionOps & SessionEventStreaming
  let dataStore: any PersistenceStoreProtocol
  let contactService: ContactService
  let cleanupCoordinator: (any ContactCleanupHandling)?

  private var eventMonitorTask: Task<Void, Never>?
  /// In-flight `flushPendingDeletedKeys`. Callers wait through
  /// `.contactDeletedCleanup`, not only `deleteContacts`.
  private var deletionFlushTask: Task<Void, Never>?
  #if DEBUG
    var testDeletionFlushWaiters = 0
  #endif
  var currentRadioID: UUID?

  /// When true, advert delta sync is deferred (full or manual contact sync).
  /// Manual pull-to-refresh also sets this without holding a primary sync claim.
  var isSyncingContacts = false

  /// 0x80 keys heard since the last delta sync.
  var pendingAdvertKeys: Set<Data> = []

  /// Phone receive times for pending 0x80 keys, keyed by public key.
  /// Stamped onto `lastHeardTimestamp` after a delta insert (or materialize)
  /// so a stale radio RTC cannot prune a contact just heard on air.
  private var pendingAdvertReceiveTimes: [Data: Date] = [:]

  /// 0x81 path-update keys waiting for the next delta sync. Tracked apart from
  /// `pendingAdvertKeys` because a path key must not create a Discover row.
  /// Keys (not a bool) so a successful incremental round can verify delivery
  /// when radio `lastmod` falls at or below the stored watermark.
  var pendingPathKeys: Set<Data> = []

  /// True when any 0x81 path key is waiting for delta sync.
  var pathSyncPending: Bool {
    !pendingPathKeys.isEmpty
  }

  /// Keys the radio deleted (0x8F) since this round drained its keys. Rolled back so
  /// a batch cannot re-save a dropped row, and skipped while reconciling. Cleared
  /// when the next round drains, so a between-round delete never undoes a later
  /// re-created contact.
  var contactsDeletedDuringSync: Set<Data> = []

  /// Drain-surviving 0x8F queue. Not `contactsDeletedDuringSync` (that is still
  /// round-scoped and cleared at drain). Flushed on foreground or `stopEventMonitoring`.
  var pendingDeletedKeys: Set<Data> = []

  enum NewAdvertFlushMode {
    case background
    case foreground
    case teardown
  }

  /// Coalesced 0x8A adverts waiting for persistence/flush.
  var pendingNewAdverts: [Data: (frame: ContactFrame, receivedAt: Date)] = [:]
  private var backgroundNewAdvertPersistTask: Task<Void, Never>?
  private var newAdvertFlushTask: Task<Void, Never>?
  var activeNewAdvertFlushMode: NewAdvertFlushMode?
  private var hasPendingForegroundContactUpdate = false

  /// Keys revived while `flushPendingDeletedKeys` is off-actor in `deleteContacts`.
  /// Read per key so a same-key 0x80 during that hop cannot cascade-delete the row.
  private let revivedDuringDeleteFlush = OSAllocatedUnfairLock(initialState: Set<Data>())

  var deltaSyncTask: Task<Void, Never>?
  /// Monotonic identity for the scheduled delta-sync round. `finishRound` clears
  /// `deltaSyncTask` only while this still matches the running round.
  var deltaSyncGeneration: UInt64 = 0
  var lastDeltaSyncEnd: ContinuousClock.Instant?
  var deltaSyncHandler: (@Sendable (_ fullRefetch: Bool) async -> AdvertContactSyncOutcome)?
  /// One-shot: the next delta sync runs as a prune-free full fetch.
  var escalateToFullRefetch = false

  /// Delta syncs that failed back to back without an intervening success.
  var consecutiveDeltaSyncFailures = 0

  /// Failed delta syncs tolerated before a round drops its drained keys. Without a
  /// cap, a handler that never succeeds repeats a full contact exchange forever.
  static let maxConsecutiveDeltaSyncFailures = 5

  /// Trailing-edge debounce clearing firmware's `LAZY_CONTACTS_WRITE_DELAY` (5 s) plus `saveContacts()`.
  public static let defaultAdvertSyncDebounce: Duration = .seconds(12)
  /// Hard cap on trailing-edge advert deferral during continuous advert storms.
  public static let defaultAdvertSyncMaxDebounce: Duration = .seconds(30)
  public static let defaultAdvertSyncMinInterval: Duration = .seconds(30)
  public static let defaultAdvertSyncBusyBackoff: Duration = .seconds(5)

  let advertSyncDebounce: Duration
  let advertSyncMaxDebounce: Duration
  let advertSyncMinInterval: Duration
  /// Backoff before re-arming after a `.busy` outcome. Shorter than
  /// `advertSyncMinInterval` so claim collisions poll cheaply without spinning.
  let advertSyncBusyBackoff: Duration
  let backgroundNewAdvertCoalesceInterval: Duration
  let clock: any Clock<Duration>
  let appStateProvider: AppStateProvider?

  var advertQuietRemaining: (@Sendable () -> Duration)?
  var batchMaxWaitRemaining: (@Sendable () -> Duration)?
  var explicitMutationQuietRemaining: (@Sendable () -> Duration)?
  var minIntervalRemaining: (@Sendable () -> Duration)?
  var busyBackoffRemaining: (@Sendable () -> Duration)?
  var bulkContactMutationDepth = 0

  /// Last overwrite-oldest deletion, used to correlate the replacement advert (0x8F then new contact).
  private var lastOverwriteDeletion: (name: String, pubKeyHex: String, time: Date)?

  /// Multicast broadcaster for advertisement and discovery events.
  /// Producers yield synchronously; consumers subscribe via `events()`.
  nonisolated let eventBroadcaster = EventBroadcaster<AdvertisementEvent>()

  // MARK: - Initialization

  init(
    session: any AdvertisingSessionOps & SessionEventStreaming,
    dataStore: any PersistenceStoreProtocol,
    contactService: ContactService,
    advertSyncDebounce: Duration = AdvertisementService.defaultAdvertSyncDebounce,
    advertSyncMaxDebounce: Duration = AdvertisementService.defaultAdvertSyncMaxDebounce,
    advertSyncMinInterval: Duration = AdvertisementService.defaultAdvertSyncMinInterval,
    advertSyncBusyBackoff: Duration = AdvertisementService.defaultAdvertSyncBusyBackoff,
    backgroundNewAdvertCoalesceInterval: Duration = .seconds(5),
    appStateProvider: AppStateProvider? = nil,
    cleanupCoordinator: (any ContactCleanupHandling)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.session = session
    self.dataStore = dataStore
    self.contactService = contactService
    self.advertSyncDebounce = advertSyncDebounce
    self.advertSyncMaxDebounce = advertSyncMaxDebounce
    self.advertSyncMinInterval = advertSyncMinInterval
    self.advertSyncBusyBackoff = advertSyncBusyBackoff
    self.backgroundNewAdvertCoalesceInterval = backgroundNewAdvertCoalesceInterval
    self.appStateProvider = appStateProvider
    self.cleanupCoordinator = cleanupCoordinator
    self.clock = clock
  }

  func isInForeground() async -> Bool {
    guard let appStateProvider else { return true }
    return await appStateProvider.isInForeground
  }

  func isRadioDeleted(_ key: Data) -> Bool {
    contactsDeletedDuringSync.contains(key) || pendingDeletedKeys.contains(key)
  }

  /// Cancels outstanding tasks only. Full teardown is ``stopEventMonitoring``
  /// (`ServiceContainer.tearDown`); deinit cannot safely clear the handler.
  deinit {
    eventMonitorTask?.cancel()
    deltaSyncTask?.cancel()
    backgroundNewAdvertPersistTask?.cancel()
  }

  // MARK: - Events

  /// Returns a fresh stream of advertisement and discovery events.
  /// Registration is synchronous, so events yielded after this call are
  /// never dropped. Consumers must re-subscribe per connection because the
  /// owning `ServiceContainer` is rebuilt on every connection.
  public nonisolated func events() -> AsyncStream<AdvertisementEvent> {
    eventBroadcaster.subscribe()
  }

  /// Ends every `events()` subscriber's for-await loop. Called by
  /// `ServiceContainer.tearDown()` so consumer tasks release the service
  /// references they hold.
  nonisolated func finishEvents() {
    eventBroadcaster.finish()
  }

  // MARK: - Event Monitoring

  /// Start monitoring MeshCore events for advertisement-related notifications
  public func startEventMonitoring(radioID: UUID) {
    eventMonitorTask?.cancel()
    currentRadioID = radioID

    eventMonitorTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      let filter = EventFilter { event in
        switch event {
        case .advertisement, .newContact, .pathUpdate,
             .traceData, .contactDeleted, .contactsFull:
          true
        case let .rxLogData(log) where log.payloadType == .trace:
          true
        default:
          false
        }
      }
      let events = await session.events(filter: filter)

      for await event in events {
        await handleEvent(event, radioID: radioID)
        if Task.isCancelled { break }
      }
    }
  }

  /// Stops event monitoring and clears advert delta-sync state.
  public func stopEventMonitoring() async {
    activeNewAdvertFlushMode = .teardown
    cancelBackgroundNewAdvertPersist()
    let monitor = eventMonitorTask
    eventMonitorTask = nil
    monitor?.cancel()
    // Drop the handler and bump deltaSyncGeneration before any await so the
    // in-flight round cannot reconcile or re-arm.
    deltaSyncHandler = nil
    let delta = deltaSyncTask
    delta?.cancel()
    deltaSyncGeneration &+= 1
    // Await `flushPendingDeletedKeys` and `flushPendingNewAdverts` before clearing
    // `currentRadioID` so queued work cannot outlive `stopEventMonitoring`.
    await monitor?.value
    if let spawnedDelta = deltaSyncTask {
      spawnedDelta.cancel()
      deltaSyncGeneration &+= 1
      await spawnedDelta.value
    }
    await delta?.value
    await flushPendingDeletedKeys()
    await flushPendingNewAdverts(mode: .teardown)
    let receiveTimes = pendingAdvertReceiveTimes
    await stampAdvertReceiveTimes(receiveTimes, radioID: currentRadioID)
    hasPendingForegroundContactUpdate = false
    activeNewAdvertFlushMode = nil
    currentRadioID = nil
    deltaSyncTask = nil
    advertQuietRemaining = nil
    batchMaxWaitRemaining = nil
    explicitMutationQuietRemaining = nil
    minIntervalRemaining = nil
    busyBackoffRemaining = nil
    bulkContactMutationDepth = 0
    pendingAdvertKeys.removeAll()
    pendingPathKeys.removeAll()
    pendingAdvertReceiveTimes.removeAll()
    escalateToFullRefetch = false
    consecutiveDeltaSyncFailures = 0
    isSyncingContacts = false
    // Keep `contactsDeletedDuringSync` across teardown so a commit still in flight
    // can roll back rows the radio deleted; the next round clears it when it drains.
  }

  /// Flushes queued 0x8F deletes and 0x8A discoveries, then re-arms delta sync.
  /// Does not re-read `isInForeground`; `AppState.handleReturnToForeground` already ran.
  public func handleReturnToForeground() async {
    cancelBackgroundNewAdvertPersist()
    await flushPendingDeletedKeys()
    await flushPendingNewAdverts(mode: .foreground)
    if hasPendingDeltaSyncWork {
      scheduleDeltaSync()
    }
  }

  func flushPendingDeletedKeys() async {
    if let deletionFlushTask {
      #if DEBUG
        testDeletionFlushWaiters += 1
        defer { testDeletionFlushWaiters -= 1 }
      #endif
      await deletionFlushTask.value
      return
    }
    await startDeletionFlush()?.value
  }

  private func startDeletionFlush() -> Task<Void, Never>? {
    if let deletionFlushTask { return deletionFlushTask }
    guard !pendingDeletedKeys.isEmpty, let radioID = currentRadioID else { return nil }

    let task = Task {
      defer {
        revivedDuringDeleteFlush.withLock { $0.removeAll() }
        deletionFlushTask = nil
      }
      while !pendingDeletedKeys.isEmpty {
        let keys = pendingDeletedKeys
        pendingDeletedKeys.removeAll()
        do {
          var contacts: [ContactDTO] = []
          for key in keys {
            if let contact = try await dataStore.fetchContact(radioID: radioID, publicKey: key) {
              contacts.append(contact)
            }
          }
          let deletedIDs = try await dataStore.deleteContacts(
            radioID: radioID,
            publicKeys: keys,
            skippingPublicKeys: { revivedDuringDeleteFlush.withLock { $0 } }
          )
          guard !deletedIDs.isEmpty else { continue }
          var deletedPublicKeys: Set<Data> = []
          for contact in contacts where deletedIDs.contains(contact.id) {
            deletedPublicKeys.insert(contact.publicKey)
            lastOverwriteDeletion = (
              name: contact.name.isEmpty ? "(unnamed)" : contact.name,
              pubKeyHex: contact.publicKey.prefix(6).uppercaseHexString(), time: Date()
            )
          }
          logger.notice("Overwrite oldest: applying \(deletedIDs.count) deletion(s)")
          await cleanupCoordinator?.handleDeletions(publicKeys: deletedPublicKeys)
          await cleanupCoordinator?.flushDeletionUpdates(contactIDs: Set(deletedIDs), updateBadge: false)
          eventBroadcaster.yield(.contactDeletedCleanup(contactIDs: deletedIDs))
          eventBroadcaster.yield(.nodeStorageFullChanged(isFull: false))
          eventBroadcaster.yield(.contactUpdated())
        } catch {
          pendingDeletedKeys.formUnion(keys)
          pendingDeletedKeys.subtract(pendingAdvertKeys)
          logger.error("Overwrite oldest: delete flush failed: \(error.localizedDescription)")
          return
        }
      }
    }
    deletionFlushTask = task
    return task
  }

  /// Records a 0x80 key for the next delta sync.
  ///
  /// A re-advert for a key in `contactsDeletedDuringSync` or `pendingDeletedKeys`
  /// means the radio re-added it after 0x8F. Clear both so later paths treat it as live.
  ///
  /// `receivedAt` is the phone clock at the 0x80 (or re-record). It is applied
  /// to `lastHeardTimestamp` once a Contact row exists so prune recency is not
  /// hostage to a stale radio RTC.
  func recordPendingAdvertKey(_ key: Data, receivedAt: Date = Date()) {
    pendingAdvertKeys.insert(key)
    contactsDeletedDuringSync.remove(key)
    pendingDeletedKeys.remove(key)
    revivedDuringDeleteFlush.withLock { $0.formUnion([key]) }
    pendingAdvertReceiveTimes[key] = receivedAt
  }

  /// Captures and removes phone receive times for keys about to drain.
  func takeAdvertReceiveTimes(for keys: Set<Data>) -> [Data: Date] {
    var times: [Data: Date] = [:]
    times.reserveCapacity(keys.count)
    for key in keys {
      if let receivedAt = pendingAdvertReceiveTimes.removeValue(forKey: key) {
        times[key] = receivedAt
      }
    }
    return times
  }

  /// Stamps `lastHeardTimestamp` for drained 0x80 keys that now have a Contact
  /// row, using each key's recorded phone receive time. Uses
  /// `touchContactHeard` so clamping matches the live 0x80 path.
  func stampAdvertReceiveTimes(_ receiveTimes: [Data: Date], radioID: UUID?) async {
    guard let radioID, !receiveTimes.isEmpty else { return }
    for (publicKey, receivedAt) in receiveTimes {
      guard !isRadioDeleted(publicKey) else { continue }
      do {
        _ = try await dataStore.touchContactHeard(
          radioID: radioID, publicKey: publicKey, at: receivedAt
        )
      } catch {
        let pubKeyHex = publicKey.uppercaseHexString()
        logger.error(
          "Post-delta lastHeard stamp failed for \(pubKeyHex): \(error.localizedDescription)"
        )
      }
    }
  }

  /// True when a delta sync still has work: pending 0x80 keys, a path update,
  /// or an owed prune-free full refetch. Re-arm sites and the empty-round
  /// guard share this definition so a future flag cannot desynchronise them.
  var hasPendingDeltaSyncWork: Bool {
    !pendingAdvertKeys.isEmpty || pathSyncPending || escalateToFullRefetch
  }

  /// Creates a local `Contact` from a pending 0x80 key so a DM that arrives
  /// inside the advert delta-sync debounce window can notify and list normally.
  ///
  /// Matches `prefix` against `pendingAdvertKeys` only (keys the radio already
  /// auto-added). Exactly one match is required; ambiguous prefixes return nil.
  /// The key stays pending so the debounced delta round still reconciles Discover
  /// and may emit `.newContactDiscovered`.
  ///
  /// - Returns: The persisted contact, or nil when no unique pending key matches
  ///   or the radio fetch / save fails.
  public func materializeContactForPendingAdvert(
    matchingPrefix prefix: Data,
    scope: ReceiveScope
  ) async -> ContactDTO? {
    guard scope.isCurrent, !prefix.isEmpty else { return nil }

    let matches = pendingAdvertKeys.filter { $0.starts(with: prefix) }
    guard matches.count == 1, let publicKey = matches.first else { return nil }

    let pubKeyHex = publicKey.uppercaseHexString()
    do {
      guard let meshContact = try await session.getContact(publicKey: publicKey) else {
        logger.info("materialize pending advert: getContact nil key=\(pubKeyHex)")
        return nil
      }
      guard scope.isCurrent, !isRadioDeleted(publicKey) else { return nil }
      let receivedAt = pendingAdvertReceiveTimes[publicKey] ?? Date()
      guard let contact = try await dataStore.materializeContactForDirectMessage(
        from: meshContact.toContactFrame(), receivedAt: receivedAt, scope: scope
      ) else { return nil }
      if scope.isCurrent {
        eventBroadcaster.yield(.contactUpdated(contact: contact, scope: scope))
      }
      return contact
    } catch {
      logger.error(
        "materialize pending advert failed key=\(pubKeyHex): \(error.localizedDescription)"
      )
      return nil
    }
  }

  /// Installs the contact delta-sync handler used after debounced 0x80/0x81 events.
  /// A non-nil handler re-arms when work is already pending (adverts, path updates,
  /// or an owed full refetch that arrived before wiring).
  public func setDeltaSyncHandler(
    _ handler: (@Sendable (_ fullRefetch: Bool) async -> AdvertContactSyncOutcome)?
  ) {
    deltaSyncHandler = handler
    if handler != nil, hasPendingDeltaSyncWork {
      scheduleDeltaSync()
    }
  }

  /// Toggle deferred contact sync during a full or manual contact sync.
  /// When set to `false` with pending work, re-arms so a mid-sync debounce does
  /// not drop keys, path updates, or an owed full refetch.
  public func setSyncingContacts(_ isSyncing: Bool) async {
    isSyncingContacts = isSyncing
    if !isSyncing, hasPendingDeltaSyncWork, await isInForeground() {
      scheduleDeltaSync()
    }
  }

  func makeCountdown(_ duration: Duration) -> @Sendable () -> Duration {
    clock.countdown(from: duration)
  }

  /// Records that a radio command or inbound room message may have armed firmware's
  /// lazy contact save timer so any sleeping delta sync waits out the flash write.
  public func noteRadioContactMutation() {
    explicitMutationQuietRemaining = makeCountdown(advertSyncDebounce)
  }

  public func beginBulkContactMutation() {
    bulkContactMutationDepth += 1
  }

  public func endBulkContactMutation(didMutateRadio: Bool) async {
    bulkContactMutationDepth = max(0, bulkContactMutationDepth - 1)
    if didMutateRadio {
      noteRadioContactMutation()
    }
    if bulkContactMutationDepth == 0, hasPendingDeltaSyncWork, deltaSyncTask == nil, await isInForeground() {
      scheduleDeltaSync()
    }
  }

  /// Handle incoming MeshCore event
  private func handleEvent(_ event: MeshEvent, radioID: UUID) async {
    switch event {
    case let .advertisement(publicKey):
      await handleAdvertEvent(publicKey: publicKey, radioID: radioID)

    case let .newContact(contact):
      await handleNewAdvertEvent(contact: contact)

    case let .pathUpdate(publicKey):
      await handlePathUpdatedEvent(publicKey: publicKey, radioID: radioID)

    case let .traceData(traceInfo):
      await handleTraceData(traceInfo: traceInfo, radioID: radioID)

    case let .rxLogData(logData) where logData.payloadType == .trace:
      if logData.packetPayload.count >= 4, let snr = logData.snr {
        let tag = logData.packetPayload.readUInt32LE(at: 0)
        let remoteSnr: Double? = logData.pathNodes.last.map {
          Double(Int8(bitPattern: $0)) / 4.0
        }
        eventBroadcaster.yield(.traceSnrObserved(tag: tag, localSnr: snr, remoteSnr: remoteSnr, radioID: radioID))
      }

    case let .contactDeleted(publicKey):
      await handleContactDeletedEvent(publicKey: publicKey, radioID: radioID)

    case .contactsFull:
      await handleContactsFullEvent()

    default:
      break
    }
  }

  // MARK: - Send Advertisement

  /// Send self advertisement to the mesh network
  /// - Parameter flood: If true, sends flood advertisement (reaches all nodes).
  ///                   If false, sends zero-hop advertisement (direct only).
  public func sendSelfAdvertisement(flood: Bool) async throws {
    do {
      try await session.sendAdvertisement(flood: flood)
    } catch let error as MeshCoreError {
      throw AdvertisementError.sessionError(error)
    }
  }

  // MARK: - Update Node Name

  /// Set the node's advertised name
  /// - Parameter name: The name to advertise (max 31 characters)
  public func setAdvertName(_ name: String) async throws {
    do {
      try await session.setName(name)
    } catch let error as MeshCoreError {
      throw AdvertisementError.sessionError(error)
    }
  }

  // MARK: - Update Location

  /// Set the node's advertised GPS coordinates
  /// - Parameters:
  ///   - latitude: Latitude in degrees (-90 to 90)
  ///   - longitude: Longitude in degrees (-180 to 180)
  public func setAdvertLocation(latitude: Double, longitude: Double) async throws {
    do {
      try await session.setCoordinates(latitude: latitude, longitude: longitude)
    } catch let error as MeshCoreError {
      throw AdvertisementError.sessionError(error)
    }
  }

  // MARK: - Private Event Handlers

  /// 0x80 change notification: the radio already updated a contact row.
  private func handleAdvertEvent(publicKey: Data, radioID: UUID) async {
    advertQuietRemaining = makeCountdown(advertSyncDebounce)
    let pubKeyHex = publicKey.uppercaseHexString()
    logger.debug("Advert event for \(pubKeyHex)")
    discoverTrace.debug("B1 0x80 ADVERT received key=\(pubKeyHex)")

    // One phone clock for touch and pending receive-time so the post-delta
    // stamp matches the air-hear moment (not a later debounce fire).
    let receivedAt = Date()
    // Visible to an in-flight `deleteContacts` on PersistenceStore. Do not
    // `pendingDeletedKeys.remove` here: a failed touch must not drop a queued 0x8F.
    revivedDuringDeleteFlush.withLock { $0.formUnion([publicKey]) }
    let inForeground = await isInForeground()

    if !inForeground {
      recordPendingAdvertKey(publicKey, receivedAt: receivedAt)
      return
    }

    // Retry touch once: a transient store error must not permanently drop the
    // advert under the empty-round guard. Recording without a successful touch
    // is also wrong (it can announce a long-known contact as new).
    var known: Bool?
    do {
      known = try await dataStore.touchContactHeard(
        radioID: radioID, publicKey: publicKey, at: receivedAt
      )
    } catch {
      logger.error("Error handling advert event (retrying once): \(error.localizedDescription)")
      do {
        known = try await dataStore.touchContactHeard(
          radioID: radioID, publicKey: publicKey, at: receivedAt
        )
      } catch {
        logger.error("Advert touch retry failed: \(error.localizedDescription)")
        known = nil
      }
    }

    if let known {
      if known {
        eventBroadcaster.yield(.contactUpdated())
      } else {
        discoverTrace.debug("B2 0x80 no local contact key=\(pubKeyHex) syncing=\(isSyncingContacts)")
        logger.debug("ADVERT received for unknown contact - scheduling delta sync")
      }
      recordPendingAdvertKey(publicKey, receivedAt: receivedAt)
    }

    // Schedule so other pending keys or a path update still run; the empty-round
    // guard no-ops when this advert alone failed both touch attempts.
    scheduleDeltaSync()
  }

  /// Handle new advertisement event - New contact discovered (manual add mode)
  private func handleNewAdvertEvent(contact: MeshContact) async {
    let contactFrame = contact.toContactFrame()
    let pubKeyHex = contactFrame.publicKey.uppercaseHexString()
    discoverTrace.debug("B1 0x8A NEW_ADVERT received key=\(pubKeyHex)")

    let receivedAt = Date()
    enqueuePendingNewAdvert(frame: contactFrame, receivedAt: receivedAt)

    if await !isInForeground() {
      scheduleBackgroundNewAdvertPersist()
      return
    }

    cancelBackgroundNewAdvertPersist()
    await flushPendingNewAdverts(mode: .foreground)
  }

  private func enqueuePendingNewAdvert(frame: ContactFrame, receivedAt: Date) {
    let key = frame.publicKey
    if let existing = pendingNewAdverts[key], existing.receivedAt > receivedAt {
      return
    }
    if pendingNewAdverts[key] == nil,
       pendingNewAdverts.count >= PersistenceStore.maxDiscoveredNodes,
       let oldestKey = pendingNewAdverts.min(by: { $0.value.receivedAt < $1.value.receivedAt })?.key {
      pendingNewAdverts.removeValue(forKey: oldestKey)
    }
    pendingNewAdverts[key] = (frame: frame, receivedAt: receivedAt)
  }

  private func scheduleBackgroundNewAdvertPersist() {
    guard backgroundNewAdvertPersistTask == nil, !pendingNewAdverts.isEmpty else { return }
    let delay = backgroundNewAdvertCoalesceInterval
    let tolerance: Duration? = delay >= .seconds(1) ? .seconds(1) : nil
    backgroundNewAdvertPersistTask = Task(priority: .utility) { [weak self] in
      do {
        try await Task.sleep(for: delay, tolerance: tolerance)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      await self?.runBackgroundNewAdvertPersist()
    }
  }

  private func cancelBackgroundNewAdvertPersist() {
    backgroundNewAdvertPersistTask?.cancel()
    backgroundNewAdvertPersistTask = nil
  }

  private func runBackgroundNewAdvertPersist() async {
    backgroundNewAdvertPersistTask = nil
    guard activeNewAdvertFlushMode != .teardown, !pendingNewAdverts.isEmpty else { return }
    if let appStateProvider {
      await appStateProvider.runBackgroundTask(named: "FlushBackgroundNewAdverts") {
        await self.flushPendingNewAdverts(mode: .background)
      }
    } else {
      await flushPendingNewAdverts(mode: .background)
    }
  }

  private func mergeNewAdvertFlushMode(
    _ current: NewAdvertFlushMode?,
    with incoming: NewAdvertFlushMode
  ) -> NewAdvertFlushMode {
    if current == .teardown || incoming == .teardown { return .teardown }
    if current == .foreground || incoming == .foreground { return .foreground }
    return .background
  }

  func flushPendingNewAdverts(mode: NewAdvertFlushMode) async {
    if let newAdvertFlushTask {
      activeNewAdvertFlushMode = mergeNewAdvertFlushMode(activeNewAdvertFlushMode, with: mode)
      await newAdvertFlushTask.value
    }
    await startNewAdvertFlush(mode: mode)?.value
    if activeNewAdvertFlushMode != .teardown, mode == .foreground {
      emitPendingForegroundContactUpdate()
    }
  }

  private func startNewAdvertFlush(mode: NewAdvertFlushMode) -> Task<Void, Never>? {
    if let newAdvertFlushTask {
      activeNewAdvertFlushMode = mergeNewAdvertFlushMode(activeNewAdvertFlushMode, with: mode)
      return newAdvertFlushTask
    }
    guard !pendingNewAdverts.isEmpty, let radioID = currentRadioID else { return nil }
    activeNewAdvertFlushMode = mergeNewAdvertFlushMode(activeNewAdvertFlushMode, with: mode)

    let task = Task(priority: mode == .background ? .utility : nil) {
      defer {
        newAdvertFlushTask = nil
        if activeNewAdvertFlushMode != .teardown {
          activeNewAdvertFlushMode = nil
        }
      }
      while !pendingNewAdverts.isEmpty {
        guard let activeRadioID = currentRadioID else { return }
        let drained = pendingNewAdverts.values.sorted { $0.receivedAt < $1.receivedAt }
        pendingNewAdverts.removeAll()
        let entries = drained.map { (frame: $0.frame, receivedAt: $0.receivedAt) }
        do {
          let results = try await dataStore.batchUpsertDiscoveredNodes(
            radioID: activeRadioID,
            entries: entries
          )
          guard activeNewAdvertFlushMode != .teardown, currentRadioID == radioID else { return }
          guard !results.isEmpty else { continue }
          emitNewContactDiscoveries(results)
          if activeNewAdvertFlushMode == .foreground {
            hasPendingForegroundContactUpdate = false
            eventBroadcaster.yield(.contactUpdated())
          } else {
            hasPendingForegroundContactUpdate = true
          }
        } catch {
          logger.error("Error handling new advert batch: \(error.localizedDescription)")
          discoverTrace.error("B2 0x8A batch upsert FAILED count=\(entries.count): \(error.localizedDescription)")
        }
      }
    }
    newAdvertFlushTask = task
    return task
  }

  private func emitNewContactDiscoveries(_ results: [(node: DiscoveredNodeDTO, isNew: Bool)]) {
    for (node, isNew) in results where isNew {
      let contactName = node.name
      let contactType = node.nodeType
      eventBroadcaster.yield(.newContactDiscovered(name: contactName, contactID: node.id, contactType: contactType))
      logOverwriteReplacementIfRecent(newContactName: contactName, newContactType: contactType)
    }
  }

  private func emitPendingForegroundContactUpdate() {
    guard activeNewAdvertFlushMode != .teardown, hasPendingForegroundContactUpdate else { return }
    hasPendingForegroundContactUpdate = false
    eventBroadcaster.yield(.contactUpdated())
  }

  /// Path changed on the radio: record the key and schedule contact delta sync.
  /// Path keys must not create Discover rows; path changes are not on-air heard evidence.
  /// Delivery is via watermark-filtered GET_CONTACTS; if radio `lastmod` is at or
  /// below the stored watermark the incremental round returns nothing and the
  /// post-round path check escalates once to a prune-free full refetch.
  private func handlePathUpdatedEvent(publicKey: Data, radioID: UUID) async {
    advertQuietRemaining = makeCountdown(advertSyncDebounce)
    let pubKeyHex = publicKey.uppercaseHexString()
    logger.debug("Path updated event for \(pubKeyHex)")
    pendingPathKeys.insert(publicKey)
    if await isInForeground() {
      scheduleDeltaSync()
    }
  }

  /// A decodable out path is written with `setPath` before success is reported.
  /// The phone row changes only after the radio accepts, and a reserved length byte is not written.
  /// Handle trace data response
  private func handleTraceData(traceInfo: TraceInfo, radioID: UUID) async {
    logger.info("Received trace data: tag=\(traceInfo.tag), hops=\(traceInfo.path.count)")
    eventBroadcaster.yield(.traceResponse(traceInfo: traceInfo, radioID: radioID))
  }

  /// Handle contact deleted event (0x8F) - device auto-deleted a contact via overwrite oldest
  private func handleContactDeletedEvent(publicKey: Data, radioID: UUID) async {
    let pubKeyPrefix = publicKey.prefix(6).uppercaseHexString()

    // ZephCore CLI `set v.contact off` also pushes 0x8F for the V-key. That is
    // not overwrite-oldest (no slot freed). Keep the local V row and leave
    // storage-full bookkeeping unchanged.
    if let selfPublicKey = try? await dataStore.fetchDevice(radioID: radioID)?.publicKey,
       VContactIdentity.isVContact(publicKey: publicKey, selfPublicKey: selfPublicKey) {
      logger.info(
        "Contact deleted push for ZephCore V-contact (\(pubKeyPrefix)...); preserving local row, not clearing storage-full"
      )
      return
    }

    // Drop pending reconcile / path keys so a deleted contact is not re-notified
    // and a surviving path key cannot escalate to an epoch-0 full refetch.
    pendingAdvertKeys.remove(publicKey)
    pendingPathKeys.remove(publicKey)
    pendingAdvertReceiveTimes.removeValue(forKey: publicKey)
    // A running delta sync can re-save or reconcile this row after the radio dropped
    // it. A key recorded outside a round is discarded when the next round drains.
    contactsDeletedDuringSync.insert(publicKey)
    // Enqueue before `isInForeground` so a concurrent flush cannot miss this
    // key while the actor is suspended.
    revivedDuringDeleteFlush.withLock { _ = $0.remove(publicKey) }
    pendingDeletedKeys.insert(publicKey)

    if await !isInForeground() {
      return
    }

    _ = startDeletionFlush()
  }

  /// Correlates an overwrite-oldest deletion with a replacement contact seen soon after.
  func logOverwriteReplacementIfRecent(newContactName: String, newContactType: ContactType) {
    guard let deletion = lastOverwriteDeletion,
          Date().timeIntervalSince(deletion.time) < 60 else { return }

    logger.notice("Overwrite oldest: '\(deletion.name)' (\(deletion.pubKeyHex)...) replaced by '\(newContactName)' (type=\(newContactType))")
    lastOverwriteDeletion = nil
  }

  /// Handle contacts full event (0x90) - device storage is full
  private func handleContactsFullEvent() async {
    logger.warning("Device node storage is full - if overwrite oldest is enabled, the next new node will trigger auto-deletion of the oldest non-favorite contact")
    eventBroadcaster.yield(.nodeStorageFullChanged(isFull: true))
  }
}

private extension Clock where Duration == Swift.Duration {
  func countdown(from duration: Duration) -> @Sendable () -> Duration {
    let start = now
    return { duration - start.duration(to: self.now) }
  }
}
