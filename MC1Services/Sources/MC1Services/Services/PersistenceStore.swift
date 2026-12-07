import Foundation
import os
import SwiftData

// MARK: - PersistenceStore Errors

public enum PersistenceStoreError: Error, Sendable {
  case deviceNotFound
  case contactNotFound
  case messageNotFound
  case channelNotFound
  case remoteNodeSessionNotFound
  case saveFailed(String)
  case fetchFailed(String)
  case invalidData
}

extension PersistenceStoreError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .deviceNotFound: "Device not found."
    case .contactNotFound: "Contact not found."
    case .messageNotFound: "Message not found."
    case .channelNotFound: "Channel not found."
    case .remoteNodeSessionNotFound: "Remote node session not found."
    case let .saveFailed(msg): "Failed to save: \(msg)"
    case let .fetchFailed(msg): "Failed to fetch: \(msg)"
    case .invalidData: "Invalid data."
    }
  }
}

// MARK: - PersistenceStore Actor

/// `DefaultSerialModelExecutor` runs jobs on the caller's thread, so a
/// main-actor caller would run SwiftData work on the main thread.  This runs
/// the actor and owns its `ModelContext` on a dedicated queue instead.
private final class StoreExecutor: SerialModelExecutor, @unchecked Sendable {
  let modelContext: ModelContext
  private let queue: DispatchSerialQueue

  init(container: ModelContainer) {
    let queue = DispatchSerialQueue(label: "PersistenceStore", autoreleaseFrequency: .workItem)
    modelContext = queue.sync { ModelContext(container) }
    self.queue = queue
  }

  func enqueue(_ job: consuming ExecutorJob) {
    queue.enqueue(job)
  }

  func asUnownedSerialExecutor() -> UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }
}

/// ModelActor for background SwiftData operations.
/// Provides per-device data isolation and thread-safe access.
public actor PersistenceStore: ModelActor, PersistenceStoreProtocol {
  public nonisolated let modelExecutor: any ModelExecutor
  public nonisolated let modelContainer: ModelContainer

  public init(modelContainer: ModelContainer) {
    modelExecutor = StoreExecutor(container: modelContainer)
    self.modelContainer = modelContainer
  }

  var receivePartitions: [UUID: ReceiveScope.Lifetime] = [:]
  var pendingEraseRadioIDs: Set<UUID>?
  private let appStateProviderLock = OSAllocatedUnfairLock<(any AppStateProvider)?>(initialState: nil)

  public nonisolated func setAppStateProvider(_ provider: (any AppStateProvider)?) {
    appStateProviderLock.withLock { $0 = provider }
  }

  func currentAppStateProvider() -> (any AppStateProvider)? {
    appStateProviderLock.withLock { $0 }
  }

  public static let recentlyBlockedRetentionLimit = 100
  nonisolated let recentlyBlockedChanges = EventBroadcaster<Void>()

  var rxLogEntryCountsByDevice: [UUID: Int] = [:]
  var unsavedRxLogInsertCount = 0
  var hasPendingDeferredStoreChanges = false
  var deferredCommitTask: Task<Void, Never>?
  var hasMigratedLegacyContactAvatars = false

  public func flushDeferredWrites() async throws {
    try commitDeferredWrites()
  }

  func commitDeferredWrites() throws {
    deferredCommitTask?.cancel()
    deferredCommitTask = nil
    let hadRxLogInserts = unsavedRxLogInsertCount > 0
    guard hadRxLogInserts || hasPendingDeferredStoreChanges else { return }
    var prunedRadioIDs: [UUID] = []
    if hadRxLogInserts {
      for radioID in Array(rxLogEntryCountsByDevice.keys) {
        if try stageRxLogPrune(radioID: radioID) {
          prunedRadioIDs.append(radioID)
        }
      }
    }
    if modelContext.hasChanges {
      try modelContext.save()
      #if DEBUG
        if hadRxLogInserts {
          rxLogInitiatedSaveCount += 1
        }
      #endif
    }
    for radioID in prunedRadioIDs {
      rxLogEntryCountsByDevice[radioID] = RxLogRetention.keepCount
    }
    unsavedRxLogInsertCount = 0
    hasPendingDeferredStoreChanges = false
  }

  #if DEBUG
    var pendingSendInsertHandler: (@Sendable () async throws -> Void)?
    var pendingSendAttemptHandler: (@Sendable () async -> Void)?
    var identityReconciliationFaultInjection: (@Sendable () throws -> Void)?
    /// Inserts since the last RxLog-initiated `modelContext.save()`. Does not
    /// count piggyback saves from other store APIs.
    var rxLogInitiatedSaveCount = 0

    /// Test-only hook fired immediately before `modelContext.save()` in `batchSaveChannels`.
    var batchSaveChannelsFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook fired immediately before `modelContext.save()` in
    /// `deleteMessagesForChannel`.
    var deleteMessagesForChannelFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook fired immediately before `modelContext.save()` in
    /// `pruneMessagesOlderThan`.
    var pruneMessagesFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook fired immediately before `modelContext.save()` in `deleteContacts`.
    var deleteContactsFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only fault-injection hook fired immediately before `modelContext.save()`
    /// in `importBackupDatabase`. Debug-only so the production API stays clean.
    /// SwiftData upserts on unique-constraint conflicts, so there is no reliable
    /// in-band way to provoke a save failure from a well-formed envelope.
    var backupImportFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook fired after `modelContext.save()` succeeds and the
    /// transaction is committed. Tests use it to cancel the outer task so
    /// they can assert post-commit behaviour of `importBackup`.
    var backupImportPostCommitHook: (@Sendable () -> Void)?

    var preparePendingSendAttemptFaultInjection: (@Sendable () throws -> Void)?
    var pendingSendAttemptSaveFaultInjection: (@Sendable (UUID) throws -> Void)?
    var pendingSendWireAttemptSaveFaultInjection: (@Sendable () async throws -> Void)?
    var prepareChannelMessageResendSaveFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook at the top of `fetchDevice(id:)`. The pairing query skips that id on throw.
    var fetchDeviceByIDFaultInjection: (@Sendable () throws -> Void)?

    var beginRadioEraseFaultInjection: (@Sendable () throws -> Void)?
    var completeRadioEraseFaultInjection: (@Sendable () throws -> Void)?

    /// Test-only hook at the top of `fetchContactIDs`. A throw leaves that fetch unfinished.
    var fetchContactIDsFaultInjection: (@Sendable () throws -> Void)?

    var recordRecentlyBlockedFaultInjection: (@Sendable () throws -> Void)?

    public func setRecordRecentlyBlockedFaultInjection(_ hook: (@Sendable () throws -> Void)?) {
      recordRecentlyBlockedFaultInjection = hook
    }

    var updateContactLastMessageFaultInjection: (@Sendable () throws -> Void)?
    var updateMessageStatusFaultInjection: (@Sendable (UUID, MessageStatus) throws -> Void)?
    var savePendingAcknowledgementFaultInjection: (@Sendable () throws -> Void)?

    func setDeleteContactsFaultInjection(_ hook: (@Sendable () throws -> Void)?) {
      deleteContactsFaultInjection = hook
    }

    /// Test-only hook fired after a Watchlist row is mutated and before its save.
    var watchlistSaveFaultInjection: (@Sendable () throws -> Void)?

    func setWatchlistSaveFaultInjection(_ hook: (@Sendable () throws -> Void)?) {
      watchlistSaveFaultInjection = hook
    }
  #endif

  /// Shared schema for MeshCore One models
  public static let schema = Schema([
    Device.self,
    Contact.self,
    Message.self,
    MessageRepeat.self,
    Reaction.self,
    Channel.self,
    RemoteNodeSession.self,
    RoomMessage.self,
    SavedTracePath.self,
    TracePathRun.self,
    RxLogEntry.self,
    DebugLogEntry.self,
    LinkPreviewData.self,
    DiscoveredNode.self,
    NodeStatusSnapshot.self,
    BlockedChannelSender.self,
    PendingRadioErase.self,
    PendingSend.self,
    RecentlyBlockedMessage.self,
    ContactAvatarRecord.self
  ])

  /// Creates a ModelContainer for the app.
  ///
  /// Schema evolution (no VersionedSchema — handled via lightweight migration):
  /// - v1→v2: Contact.outPathLength, DiscoveredNode.outPathLength changed Int8→UInt8.
  ///          SQLite INTEGER is identical; leftover Int8 flood sentinels (-1)
  ///          still trap UInt8 fetch (SwiftData value-preserves, not bit-cast).
  ///          Added MessageRepeat.pathLength (UInt8, default 0).
  ///          Added SavedTracePath.hashSize (Int, default 1).
  /// - v2→v3: Added PendingSend (new table; no migration impact on existing rows).
  /// - v3→v4: Added PendingSend.attemptCount (Int?, default nil). Existing rows
  ///          lightweight-migrate to NULL; PersistenceStore.warmUp() runs
  ///          purgeLegacyAttemptCountRows() on connect to delete any nil row.
  /// - v4→v5: Added TracePathRun.id uniqueness (run ids are minted once and
  ///          immutable, and backup import dedupes them store-wide, so existing
  ///          stores hold no duplicates) and RxLogEntry [radioID, receivedAt]
  ///          index.
  /// - v5→v6: Added Contact.avatarImageData (Data?, default nil) storing a
  ///          user-picked profile picture as a compressed JPEG blob.
  /// - v6→v7: DiscoveredNode.outPathLength changed UInt8→Int so leftover -1
  ///          rows fetch. DTO still exposes UInt8 via truncatingIfNeeded.
  /// - v7→v8: Contact.outPathLength changed UInt8→Int for the same leftover
  ///          Int8 flood sentinel. DTO still exposes UInt8 via truncatingIfNeeded.
  /// - v8→v9: Added Contact.isPinned (Bool, default false). Channel.isFavorite and
  ///          RemoteNodeSession.isFavorite renamed to isPinned via originalName (same column).
  /// - v9→v10: Added local Text Rules identities, review entries, and pending radio erase targets.
  ///          Added NodeStatusSnapshot.selfRadioID (UUID?, default nil). Existing rows
  ///          stay remote history. Self telemetry rows store the Device's radioID.
  /// - v10→v11: Added PendingSend.nextWireAttempt (UInt8, default 0). Existing rows
  ///          migrate to 0 with no backfill from attemptCount, so one in-flight row can replay attempt 0.
  /// - v11→v12: Added Contact Watchlist membership and firmware version.
  /// - v12→v13: Added ContactAvatarRecord (publicKeyHex unique, imageData external storage)
  ///            and Contact [\.publicKey] index. Contact.avatarImageData remains as a legacy
  ///            column drained by performContactAvatarMigration().
  public static func createContainer(inMemory: Bool = false) throws -> ModelContainer {
    if !inMemory {
      let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
    }

    let configuration = ModelConfiguration(
      schema: schema,
      isStoredInMemoryOnly: inMemory,
      allowsSave: true
    )
    return try ModelContainer(for: schema, configurations: [configuration])
  }

  // MARK: - Database Warm-up

  /// Forces SwiftData to initialize the database.
  /// Call this early in app lifecycle to avoid lazy initialization during user operations.
  public func warmUp() throws {
    // Perform a simple fetch to trigger modelContext initialization
    _ = try modelContext.fetchCount(FetchDescriptor<Device>())

    // Repeat both idempotent purges on each connection so removal and re-pairing
    // can recover without requiring a process restart.
    let logger = Logger(subsystem: "com.mc1", category: "PersistenceStore.warmUp")
    do {
      try purgeOrphanPendingSends()
    } catch {
      logger.warning("purgeOrphanPendingSends failed: \(error.localizedDescription, privacy: .public)")
    }
    do {
      try purgeLegacyAttemptCountRows()
    } catch {
      logger.warning("purgeLegacyAttemptCountRows failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Discovered Nodes

  /// Per-radio cap for the discover list. Public so UI copy and import trim share one source of truth.
  public static let maxDiscoveredNodes = 1000

  /// Inbound advert hop counts heard via the RX log before the matching node row exists.
  /// The firmware emits the 0x88 RX packet before the 0x80 advert push that creates the row,
  /// so a keyed write would otherwise miss on first contact. Buffered here and drained by the
  /// upsert when the row lands. Bounded; the partner advert normally drains an entry at once.
  private var pendingInboundHops: [PendingHopKey: PendingHop] = [:]
  private let maxPendingInboundHops = maxDiscoveredNodes

  private struct PendingHopKey: Hashable {
    let radioID: UUID
    let publicKey: Data
  }

  private struct PendingHop {
    let hopCount: Int
    let advertTimestamp: UInt32?
  }

  public func upsertDiscoveredNode(
    radioID: UUID,
    from frame: ContactFrame,
    receivedAt: Date = Date()
  ) throws -> (node: DiscoveredNodeDTO, isNew: Bool) {
    let results = try batchUpsertDiscoveredNodes(
      radioID: radioID,
      entries: [(frame: frame, receivedAt: receivedAt)]
    )
    return results[0]
  }

  public func batchUpsertDiscoveredNodes(
    radioID: UUID,
    entries: [(frame: ContactFrame, receivedAt: Date)]
  ) throws -> [(node: DiscoveredNodeDTO, isNew: Bool)] {
    guard !entries.isEmpty else { return [] }
    let targetRadioID = radioID
    let uniqueKeys = Array(Set(entries.map(\.frame.publicKey)))
    let existingNodes: [DiscoveredNode]
    if uniqueKeys.count == 1, let targetKey = uniqueKeys.first {
      var descriptor = FetchDescriptor<DiscoveredNode>(
        predicate: #Predicate<DiscoveredNode> { $0.radioID == targetRadioID && $0.publicKey == targetKey }
      )
      descriptor.fetchLimit = 1
      existingNodes = try modelContext.fetch(descriptor)
    } else {
      existingNodes = try fetchInChunks(keys: uniqueKeys) { chunk in
        let descriptor = FetchDescriptor<DiscoveredNode>(
          predicate: #Predicate<DiscoveredNode> { $0.radioID == targetRadioID && chunk.contains($0.publicKey) }
        )
        return try modelContext.fetch(descriptor)
      }
    }
    var existingByKey: [Data: DiscoveredNode] = [:]
    for node in existingNodes {
      existingByKey[node.publicKey] = node
    }

    var results: [(node: DiscoveredNodeDTO, isNew: Bool)] = []
    results.reserveCapacity(entries.count)
    var insertedAny = false

    for (frame, receivedAt) in entries {
      let node: DiscoveredNode
      let isNew: Bool
      if let existingNode = existingByKey[frame.publicKey] {
        applyDiscoveredNodeFrame(frame, receivedAt: receivedAt, to: existingNode)
        node = existingNode
        isNew = false
      } else {
        node = makeDiscoveredNode(radioID: radioID, from: frame, receivedAt: receivedAt)
        modelContext.insert(node)
        existingByKey[frame.publicKey] = node
        insertedAny = true
        isNew = true
      }
      applyPendingInboundHop(to: node)
      results.append((node: DiscoveredNodeDTO(from: node), isNew: isNew))
    }

    if insertedAny {
      try enforceDiscoveredNodeCap(radioID: radioID)
    }

    try modelContext.save()

    return results
  }

  private func applyDiscoveredNodeFrame(_ frame: ContactFrame, receivedAt: Date, to existingNode: DiscoveredNode) {
    guard receivedAt >= existingNode.lastHeard else { return }
    existingNode.name = frame.name
    existingNode.typeRawValue = frame.typeRawValue
    existingNode.lastHeard = receivedAt
    existingNode.lastAdvertTimestamp = frame.lastAdvertTimestamp
    existingNode.latitude = frame.latitude
    existingNode.longitude = frame.longitude
    existingNode.outPathLength = Int(frame.outPathLength)
    existingNode.outPath = frame.outPath
  }

  private func makeDiscoveredNode(radioID: UUID, from frame: ContactFrame, receivedAt: Date) -> DiscoveredNode {
    DiscoveredNode(
      radioID: radioID,
      publicKey: frame.publicKey,
      name: frame.name,
      typeRawValue: frame.typeRawValue,
      lastHeard: receivedAt,
      lastAdvertTimestamp: frame.lastAdvertTimestamp,
      latitude: frame.latitude,
      longitude: frame.longitude,
      outPathLength: frame.outPathLength,
      outPath: frame.outPath
    )
  }

  public func setInboundHopCount(radioID: UUID, publicKey: Data, hopCount: Int, advertTimestamp: UInt32?) throws {
    let targetRadioID = radioID
    let targetKey = publicKey
    let predicate = #Predicate<DiscoveredNode> { node in
      node.radioID == targetRadioID && node.publicKey == targetKey
    }
    var descriptor = FetchDescriptor<DiscoveredNode>(predicate: predicate)
    descriptor.fetchLimit = 1
    // No row yet: buffer the pair so the advert upsert drains it on first contact.
    guard let node = try modelContext.fetch(descriptor).first else {
      bufferPendingInboundHop(radioID: targetRadioID, publicKey: targetKey, hopCount: hopCount, advertTimestamp: advertTimestamp)
      return
    }
    guard let adopted = adoptInboundHop(
      storedHops: node.inboundHopCount,
      storedTimestamp: node.inboundHopAdvertTimestamp,
      incomingHops: hopCount,
      incomingTimestamp: advertTimestamp
    ) else {
      return
    }
    node.inboundHopCount = adopted.hopCount
    node.inboundHopAdvertTimestamp = adopted.advertTimestamp
    hasPendingDeferredStoreChanges = true
    scheduleDeferredCommit()
  }

  /// Stash an inbound hop count heard before its node row exists. Applies the same adopt rule
  /// as the live-row path. Evicts an arbitrary entry past the cap so a flood of never-resolved
  /// adverts can't grow this without bound.
  private func bufferPendingInboundHop(radioID: UUID, publicKey: Data, hopCount: Int, advertTimestamp: UInt32?) {
    let key = PendingHopKey(radioID: radioID, publicKey: publicKey)
    let existing = pendingInboundHops[key]
    guard let adopted = adoptInboundHop(
      storedHops: existing?.hopCount,
      storedTimestamp: existing?.advertTimestamp,
      incomingHops: hopCount,
      incomingTimestamp: advertTimestamp
    ) else { return }
    if existing == nil,
       pendingInboundHops.count >= maxPendingInboundHops,
       let evicted = pendingInboundHops.keys.first {
      pendingInboundHops.removeValue(forKey: evicted)
    }
    pendingInboundHops[key] = PendingHop(hopCount: adopted.hopCount, advertTimestamp: adopted.advertTimestamp)
  }

  /// Apply and clear any inbound hop count buffered before this row existed.
  private func applyPendingInboundHop(to node: DiscoveredNode) {
    let key = PendingHopKey(radioID: node.radioID, publicKey: node.publicKey)
    guard let buffered = pendingInboundHops.removeValue(forKey: key) else { return }
    if let adopted = adoptInboundHop(
      storedHops: node.inboundHopCount,
      storedTimestamp: node.inboundHopAdvertTimestamp,
      incomingHops: buffered.hopCount,
      incomingTimestamp: buffered.advertTimestamp
    ) {
      node.inboundHopCount = adopted.hopCount
      node.inboundHopAdvertTimestamp = adopted.advertTimestamp
    }
  }

  private func enforceDiscoveredNodeCap(radioID: UUID) throws {
    let targetRadioID = radioID
    let countPredicate = #Predicate<DiscoveredNode> { $0.radioID == targetRadioID }
    let countDescriptor = FetchDescriptor<DiscoveredNode>(predicate: countPredicate)
    let count = try modelContext.fetchCount(countDescriptor)

    if count > Self.maxDiscoveredNodes {
      var oldestDescriptor = FetchDescriptor<DiscoveredNode>(
        predicate: countPredicate,
        sortBy: [SortDescriptor(\.lastHeard, order: .forward)]
      )
      oldestDescriptor.fetchLimit = count - Self.maxDiscoveredNodes
      let toDelete = try modelContext.fetch(oldestDescriptor)
      for node in toDelete {
        modelContext.delete(node)
      }
      let logger = Logger(subsystem: "com.mc1", category: "PersistenceStore")
      logger.warning("DiscoveredNode cap exceeded, evicted \(toDelete.count) oldest nodes")
    }
  }

  public func fetchDiscoveredNodes(radioID: UUID) throws -> [DiscoveredNodeDTO] {
    let targetRadioID = radioID
    let predicate = #Predicate<DiscoveredNode> { $0.radioID == targetRadioID }
    let descriptor = FetchDescriptor<DiscoveredNode>(predicate: predicate)
    let nodes = try modelContext.fetch(descriptor)
    return nodes.map { DiscoveredNodeDTO(from: $0) }
  }

  public func deleteDiscoveredNode(id: UUID) throws {
    let targetID = id
    let predicate = #Predicate<DiscoveredNode> { $0.id == targetID }
    var descriptor = FetchDescriptor<DiscoveredNode>(predicate: predicate)
    descriptor.fetchLimit = 1
    if let node = try modelContext.fetch(descriptor).first {
      modelContext.delete(node)
      try modelContext.save()
    }
  }

  public func clearDiscoveredNodes(radioID: UUID) throws {
    let targetRadioID = radioID
    let predicate = #Predicate<DiscoveredNode> { $0.radioID == targetRadioID }
    let descriptor = FetchDescriptor<DiscoveredNode>(predicate: predicate)
    let nodes = try modelContext.fetch(descriptor)
    for node in nodes {
      modelContext.delete(node)
    }
    try modelContext.save()
  }
}
