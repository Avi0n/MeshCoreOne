import CoreLocation
import Foundation
import SwiftData

/// Slot 0 is reserved for the public channel (`Channel.isPublicChannel` is `index == 0`),
/// so backup-channel relocation never assigns a non-public channel there.
private let firstRelocatableChannelIndex = 1

// MARK: - Batch Insert

extension PersistenceStore {
  /// Inserts DTOs into the model context, skipping any whose `key` is
  /// already in `existingKeys`. Covers the "insert if absent" shape used
  /// by most backup batch-insert paths.
  ///
  /// Dedup is by business `key`; each model's surrogate `id` is a random UUIDv4 minted once
  /// at creation, so a colliding `id` with a divergent business key is statistically
  /// unreachable on any normal path. We deliberately do not re-mint ids here: re-minting a
  /// child's `id` would orphan its inbound foreign keys (`Reaction.messageID`/
  /// `MessageRepeat.messageID` key on `Message.id`; `replyToID` is rewritten only for
  /// duplicate parents). Only Device (recurring CBPeripheral id), Channel (children key by
  /// slot/`channelIndex`, never `Channel.id`), and DiscoveredNode (no inbound FKs) re-mint,
  /// via `batchInsertDevices`, `batchInsertChannels`, and `batchInsertDiscoveredNodes`.
  /// If an `id` ever becomes content-derived or reused across rows, revisit this — a
  /// colliding insert would upsert the local row.
  @discardableResult
  private func insertUnique<DTO, Key: Hashable>(
    _ dtos: [DTO],
    existingKeys: Set<Key>,
    key: (DTO) -> Key,
    construct: (DTO) -> some PersistentModel
  ) -> (inserted: Int, skipped: Int) {
    var knownKeys = existingKeys
    var inserted = 0
    var skipped = 0
    for dto in dtos {
      if !knownKeys.insert(key(dto)).inserted {
        skipped += 1
        continue
      }
      modelContext.insert(construct(dto))
      inserted += 1
    }
    return (inserted, skipped)
  }

  /// Inserts DTOs whose parent exists in `existingParentIDs`, skipping
  /// orphans or duplicate keys. Inserted DTOs contribute their parent
  /// ID to `affectedParentIDs` for downstream recompute work.
  @discardableResult
  private func insertUniqueWithParent<DTO, Key: Hashable, ParentKey: Hashable>(
    _ dtos: [DTO],
    existingKeys: Set<Key>,
    existingParentIDs: Set<ParentKey>,
    parentID: (DTO) -> ParentKey,
    key: (DTO) -> Key,
    construct: (DTO) -> some PersistentModel
  ) -> (inserted: Int, skipped: Int, affectedParentIDs: Set<ParentKey>) {
    var knownKeys = existingKeys
    var inserted = 0
    var skipped = 0
    var affectedParentIDs = Set<ParentKey>()
    for dto in dtos {
      let parent = parentID(dto)
      guard existingParentIDs.contains(parent) else {
        skipped += 1
        continue
      }
      if !knownKeys.insert(key(dto)).inserted {
        skipped += 1
        continue
      }
      modelContext.insert(construct(dto))
      affectedParentIDs.insert(parent)
      inserted += 1
    }
    return (inserted, skipped, affectedParentIDs)
  }

  @discardableResult
  func batchInsertDevices(
    _ dtos: [DeviceDTO],
    existingKeys: Set<Data>
  ) throws -> (inserted: Int, skipped: Int) {
    // Remint Device ID to avoid upserting a local row with the source phone's handle.
    // Children retain their Radio ID; public-key reconciliation reconnects the imported record.
    insertUnique(
      dtos,
      existingKeys: existingKeys,
      key: \.publicKey,
      construct: { Device(dto: $0.cleanedForImport().copy { $0.id = UUID() }) }
    )
  }

  @discardableResult
  func batchInsertContacts(
    _ dtos: [ContactDTO],
    radioIDs: Set<UUID>
  ) throws -> (inserted: Int, skipped: Int, merged: Int, contactIDsByKey: [String: UUID]) {
    var existingContactsByKey = try fetchExistingContactsByKey(radioIDs: radioIDs)
    let devices = try modelContext.fetch(FetchDescriptor<Device>())
    let vContactKeysByRadioID: [UUID: Data] = devices.reduce(into: [:]) { map, device in
      if let vKey = VContactIdentity.publicKey(forSelfPublicKey: device.publicKey) {
        map[device.radioID] = vKey
      }
    }
    let avatarKeys = Array(Set(dtos.compactMap { Self.avatarKey(for: $0.publicKey) }))
    var existingAvatarHexes: Set<String>
    if avatarKeys.isEmpty {
      existingAvatarHexes = []
    } else {
      let existingAvatars = try fetchInChunks(keys: avatarKeys) { chunk in
        let predicate = #Predicate<ContactAvatarRecord> { chunk.contains($0.publicKeyHex) }
        return try modelContext.fetch(FetchDescriptor(predicate: predicate))
      }
      existingAvatarHexes = Set(existingAvatars.map(\.publicKeyHex))
    }

    var preferredBackupCandidatesByHex: [String: ContactDTO] = [:]
    for dto in dtos {
      guard let hex = Self.avatarKey(for: dto.publicKey),
            Self.normalizedAvatarData(dto.avatarImageData) != nil else {
        continue
      }
      if let current = preferredBackupCandidatesByHex[hex] {
        if Self.avatarCandidateOutranks(
          (dto.lastMessageDate, dto.lastHeardTimestamp ?? 0, dto.lastModified, dto.id),
          (current.lastMessageDate, current.lastHeardTimestamp ?? 0, current.lastModified, current.id)
        ) {
          preferredBackupCandidatesByHex[hex] = dto
        }
      } else {
        preferredBackupCandidatesByHex[hex] = dto
      }
    }
    let preferredBackupAvatarsByHex = preferredBackupCandidatesByHex.compactMapValues {
      Self.normalizedAvatarData($0.avatarImageData)
    }
    var contactIDsByKey: [String: UUID] = [:]
    contactIDsByKey.reserveCapacity(dtos.count)
    var inserted = 0
    var skipped = 0
    var merged = 0
    for dto in dtos {
      let isVContact = vContactKeysByRadioID[dto.radioID] == dto.publicKey
      let key = contactKey(radioID: dto.radioID, publicKey: dto.publicKey)
      if let existing = existingContactsByKey[key] {
        var didMerge = mergeBackupMetadata(into: existing, from: dto, allowWatchlistMembership: !isVContact)
        if let hex = Self.avatarKey(for: dto.publicKey),
           !existingAvatarHexes.contains(hex),
           let backupAvatar = preferredBackupAvatarsByHex[hex] {
          modelContext.insert(ContactAvatarRecord(publicKeyHex: hex, imageData: backupAvatar))
          existingAvatarHexes.insert(hex)
          didMerge = true
        }
        if didMerge {
          merged += 1
        }
        skipped += 1
        contactIDsByKey[key] = existing.id
        continue
      }
      let contact = Contact(dto: dto)
      if isVContact {
        contact.isMyNode = false
      }
      // A shareable backup must not grant remote CLI on a newly inserted contact.
      contact.flags = contact.flags & ~ContactFlags.remoteCLIAllowed.rawValue
      // Same future-clock clamp as mergeBackupMetadata so an insert-only
      // future stamp cannot pin sort/prune under max-wins.
      contact.lastHeardTimestamp = clampedBackupLastHeardTimestamp(dto.lastHeardTimestamp)
      modelContext.insert(contact)
      if let hex = Self.avatarKey(for: dto.publicKey),
         !existingAvatarHexes.contains(hex),
         let backupAvatar = preferredBackupAvatarsByHex[hex] {
        modelContext.insert(ContactAvatarRecord(publicKeyHex: hex, imageData: backupAvatar))
        existingAvatarHexes.insert(hex)
      }
      existingContactsByKey[key] = contact
      contactIDsByKey[key] = contact.id
      inserted += 1
    }

    for radioID in Set(dtos.map(\.radioID)) {
      try bindRecentlyBlockedContacts(radioID: radioID)
    }
    return (inserted, skipped, merged, contactIDsByKey)
  }

  /// Outcome of reconciling backup channels against local channels.
  ///
  /// `channelIndexRemap` maps `radioID -> [backupIndex: localIndex]` for every channel
  /// whose placement differs from its backup slot, and `droppedChannelIndices` lists the
  /// `(radioID, backupIndex)` slots that had no free local placement. The caller applies
  /// both to channel messages before insert.
  ///
  /// `insertedLocalIndices` lists the local slots a foreign backup channel newly occupied
  /// (every insert, whether relocated or placed at its own free index). These are the only
  /// slots whose local channel identity changed, so they — together with `droppedChannelIndices`
  /// — are the slots whose chat drafts the caller must clear. Slots reached via secret/slot
  /// merge are excluded: their occupant is unchanged, so their draft stays valid.
  struct ChannelBatchInsertResult {
    let inserted: Int
    let skipped: Int
    let merged: Int
    let dropped: Int
    let channelIndexRemap: [UUID: [UInt8: UInt8]]
    let droppedChannelIndices: [UUID: Set<UInt8>]
    let insertedLocalIndices: [UUID: Set<UInt8>]
  }

  /// Reconciles backup channels against local channels by stable cryptographic identity
  /// `(radioID, secret)`, treating the slot `index` as mere placement. A backup channel
  /// whose secret matches a local channel merges into it (and records a message-index
  /// remap if the slot differs); a backup channel with no local secret match is placed at
  /// its own slot when free, otherwise relocated to the lowest free slot within the
  /// radio's channel capacity. Channels with an empty (all-zero) secret carry no stable
  /// identity — the public channel and unconfigured slots — so they fall back to
  /// index-based placement, matching legacy behavior and keeping distinct empty-secret
  /// slots from collapsing.
  ///
  /// A backup channel with no free slot is dropped and reported via `skipped`; its
  /// messages are dropped by the caller because no placement exists.
  @discardableResult
  func batchInsertChannels(
    _ dtos: [ChannelDTO],
    radioIDs: Set<UUID>,
    maxChannelsByRadioID: [UUID: UInt8] = [:]
  ) throws -> ChannelBatchInsertResult {
    let existingChannels = try fetchExistingChannels(radioIDs: radioIDs)

    var localChannelsBySecret: [UUID: [Data: Channel]] = [:]
    var occupiedIndicesByRadioID: [UUID: Set<UInt8>] = [:]
    var localChannelByIndex: [UUID: [UInt8: Channel]] = [:]
    for channel in existingChannels {
      occupiedIndicesByRadioID[channel.radioID, default: []].insert(channel.index)
      localChannelByIndex[channel.radioID, default: [:]][channel.index] = channel
      if channelHasStableSecret(channel.secret) {
        localChannelsBySecret[channel.radioID, default: [:]][channel.secret] = channel
      }
    }

    var inserted = 0
    var skipped = 0
    var merged = 0
    var dropped = 0
    var channelIndexRemap: [UUID: [UInt8: UInt8]] = [:]
    var droppedChannelIndices: [UUID: Set<UInt8>] = [:]
    var insertedLocalIndices: [UUID: Set<UInt8>] = [:]

    // Sort by (radioID, index) so free-slot assignment is deterministic regardless of
    // the envelope's array order.
    let orderedDTOs = dtos.sorted {
      $0.radioID == $1.radioID ? $0.index < $1.index : $0.radioID.uuidString < $1.radioID.uuidString
    }

    for dto in orderedDTOs {
      let radioID = dto.radioID

      if channelHasStableSecret(dto.secret),
         let existing = localChannelsBySecret[radioID]?[dto.secret] {
        if mergeBackupMetadata(into: existing, from: dto) {
          merged += 1
        }
        skipped += 1
        if existing.index != dto.index {
          channelIndexRemap[radioID, default: [:]][dto.index] = existing.index
        }
        continue
      }

      // Empty-secret channels reconcile by slot (the public channel's slot is its
      // identity); a local channel already in that slot is the merge target.
      if !channelHasStableSecret(dto.secret),
         let existing = localChannelByIndex[radioID]?[dto.index] {
        if mergeBackupMetadata(into: existing, from: dto) {
          merged += 1
        }
        skipped += 1
        continue
      }

      guard let placementIndex = resolveChannelPlacementIndex(
        backupIndex: dto.index,
        occupiedIndices: occupiedIndicesByRadioID[radioID] ?? [],
        maxChannels: maxChannelsByRadioID[radioID]
      ) else {
        backupLogger.warning(
          "Backup channel at slot \(dto.index) for radio \(radioID.uuidString) has no free local slot; dropping it and its messages."
        )
        dropped += 1
        droppedChannelIndices[radioID, default: []].insert(dto.index)
        continue
      }

      // Re-mint the surrogate id on insert so a backup channel can never upsert a live
      // local channel that shares its `@Attribute(.unique)` id (e.g. re-importing a stale
      // backup after the same slot was reconfigured and its secret rotated in place).
      // Channel has no inbound foreign key, so the fresh id breaks no message/reaction
      // linkage (those key by channelIndex). Mirrors `batchInsertDevices`.
      let relocatedDTO = placementIndex == dto.index ? dto : dto.with(index: placementIndex)
      let placedDTO = relocatedDTO.with(id: UUID())
      let channel = Channel(dto: placedDTO)
      modelContext.insert(channel)
      occupiedIndicesByRadioID[radioID, default: []].insert(placementIndex)
      localChannelByIndex[radioID, default: [:]][placementIndex] = channel
      if channelHasStableSecret(channel.secret) {
        localChannelsBySecret[radioID, default: [:]][channel.secret] = channel
      }
      insertedLocalIndices[radioID, default: []].insert(placementIndex)
      if placementIndex != dto.index {
        channelIndexRemap[radioID, default: [:]][dto.index] = placementIndex
      }
      inserted += 1
    }
    return ChannelBatchInsertResult(
      inserted: inserted,
      skipped: skipped,
      merged: merged,
      dropped: dropped,
      channelIndexRemap: channelIndexRemap,
      droppedChannelIndices: droppedChannelIndices,
      insertedLocalIndices: insertedLocalIndices
    )
  }

  /// Lowest free slot for a relocating channel: prefer the backup's own slot when free,
  /// otherwise the lowest unoccupied index within `[firstRelocatableChannelIndex, maxChannels)`
  /// so slot 0 stays reserved for the public channel. Returns nil when no slot is free so the
  /// caller can drop the channel rather than mis-associate it. When `maxChannels` is unavailable
  /// (no matching device DTO), the search is bounded by the highest occupied slot plus one so it
  /// still terminates without inventing a capacity.
  private func resolveChannelPlacementIndex(
    backupIndex: UInt8,
    occupiedIndices: Set<UInt8>,
    maxChannels: UInt8?
  ) -> UInt8? {
    if !occupiedIndices.contains(backupIndex) {
      return backupIndex
    }
    let upperBound = if let maxChannels {
      Int(maxChannels)
    } else {
      Int(occupiedIndices.max() ?? 0) + 1
    }
    guard upperBound > firstRelocatableChannelIndex else { return nil }
    for candidate in firstRelocatableChannelIndex..<upperBound where !occupiedIndices.contains(UInt8(candidate)) {
      return UInt8(candidate)
    }
    return nil
  }

  /// A channel secret carries stable cryptographic identity only when it is non-empty.
  /// An all-zero secret marks the public channel or an unconfigured slot, which is keyed
  /// by slot index instead.
  private func channelHasStableSecret(_ secret: Data) -> Bool {
    !secret.isEmpty && !secret.allSatisfy { $0 == 0 }
  }

  private struct CachedIncomingDatagram {
    let id: UUID
    let radioID: UUID
    let channelIndex: UInt8
    let timestamp: UInt32
    let dataType: UInt16
    let dataField: Data
  }

  /// Incoming `ChannelAppDataEnvelope` datagram on this radio and local slot with matching data
  /// type and payload within `ChannelAppDataEnvelope.datagramMatchWindowSeconds`, including earlier imports.
  private func matchingImportedIncomingDatagram(
    dataType: UInt16?,
    blob: Data?,
    dto: MessageDTO,
    accepted: [CachedIncomingDatagram],
    storedCache: inout [String: [CachedIncomingDatagram]]
  ) throws -> UUID? {
    guard dto.direction == .incoming,
          let channelIndex = dto.channelIndex,
          let dataType,
          let blob else { return nil }
    let cacheKey = "\(dto.radioID.uuidString)-\(channelIndex)"
    if storedCache[cacheKey] == nil {
      storedCache[cacheKey] = try fetchIncomingDatagramMessages(
        radioID: dto.radioID,
        channelIndex: channelIndex
      ).compactMap { row in
        guard let rowType = row.channelDatagramDataType,
              let rowField = row.channelDatagramDataField else { return nil }
        return CachedIncomingDatagram(
          id: row.id,
          radioID: row.radioID,
          channelIndex: channelIndex,
          timestamp: row.timestamp,
          dataType: rowType,
          dataField: rowField
        )
      }
    }
    let stored = storedCache[cacheKey] ?? []
    let window = ChannelAppDataEnvelope.datagramMatchWindow(around: dto.timestamp)
    if let match = stored.first(where: { window.contains($0.timestamp) && $0.dataType == dataType && $0.dataField == blob }) {
      return match.id
    }
    return accepted.first(where: {
      $0.radioID == dto.radioID &&
        $0.channelIndex == channelIndex &&
        window.contains($0.timestamp) &&
        $0.dataType == dataType &&
        $0.dataField == blob
    })?.id
  }

  @discardableResult
  func batchInsertMessages(
    _ dtos: [MessageDTO],
    existingKeys: Set<String>,
    existingIDsByKey: [String: [UUID]]
  ) throws -> (
    counts: PerTypeCounts,
    messageIDByBackupID: [UUID: UUID],
    skippedIncomingParents: [(localMessageID: UUID, dto: MessageDTO)]
  ) {
    var knownKeys = existingKeys
    var idsByKey = existingIDsByKey
    var knownIDs = Set(existingIDsByKey.values.flatMap(\.self))
    var messageIDByBackupID: [UUID: UUID] = [:]
    var skippedIncomingParents: [(localMessageID: UUID, dto: MessageDTO)] = []
    var skippedOutgoingMessages: [MessageDTO] = []
    var toInsert: [MessageDTO] = []
    toInsert.reserveCapacity(dtos.count)
    var skipped = 0
    var merged = 0
    var acceptedIncomingDatagrams: [CachedIncomingDatagram] = []
    var storedIncomingDatagrams: [String: [CachedIncomingDatagram]] = [:]

    // Pass 1: resolve duplicates and build the backup→local ID remap. Doing this
    // before any insert lets pass 2 rewrite replyToID onto winning local UUIDs,
    // so reply chains survive imports where the parent already exists locally.
    for dto in dtos {
      let key = messageBackupKey(for: dto)
      let incomingDatagramType = dto.direction == .incoming ? dto.channelDatagramDataType : nil
      let incomingDatagramBlob = dto.direction == .incoming ? dto.channelDatagramDataField : nil
      let isIncomingClocklessDatagram = incomingDatagramBlob != nil && !dto.hasWireSendTime
      if !isIncomingClocklessDatagram, knownKeys.contains(key) {
        // Deterministic tiebreak when multiple locals share a key.
        let winning = idsByKey[key]?.min(by: { $0.uuidString < $1.uuidString })
        if let winning, winning != dto.id {
          messageIDByBackupID[dto.id] = winning
        }
        if dto.direction == .incoming {
          skippedIncomingParents.append((localMessageID: winning ?? dto.id, dto: dto))
        } else {
          skippedOutgoingMessages.append(dto)
        }
        skipped += 1
        continue
      }
      if let matchID = try matchingImportedIncomingDatagram(
        dataType: incomingDatagramType,
        blob: incomingDatagramBlob,
        dto: dto,
        accepted: acceptedIncomingDatagrams,
        storedCache: &storedIncomingDatagrams
      ) {
        if matchID != dto.id {
          messageIDByBackupID[dto.id] = matchID
        }
        skippedIncomingParents.append((localMessageID: matchID, dto: dto))
        knownKeys.insert(key)
        idsByKey[key, default: []].append(matchID)
        skipped += 1
        continue
      }
      // Message.id is unique; skip so this unsaved context does not hold two
      // objects for one identity.
      if !knownIDs.insert(dto.id).inserted {
        skipped += 1
        continue
      }
      knownKeys.insert(key)
      idsByKey[key, default: []].append(dto.id)
      toInsert.append(dto)
      if let channelIndex = dto.channelIndex,
         let incomingDatagramType,
         let incomingDatagramBlob {
        acceptedIncomingDatagrams.append(CachedIncomingDatagram(
          id: dto.id,
          radioID: dto.radioID,
          channelIndex: channelIndex,
          timestamp: dto.timestamp,
          dataType: incomingDatagramType,
          dataField: incomingDatagramBlob
        ))
      }
    }

    // Pass 2: insert, rewriting replyToID through the remap so retained messages
    // point at the winning local parent rather than a skipped backup UUID.
    for var dto in toInsert {
      if let replyTo = dto.replyToID, let winning = messageIDByBackupID[replyTo] {
        dto.replyToID = winning
      }
      if let targetID = dto.reactionTargetMessageID, let winning = messageIDByBackupID[targetID] {
        dto.reactionTargetMessageID = winning
      }
      modelContext.insert(Message(dto: dto))
    }

    for var dto in skippedOutgoingMessages {
      if let targetID = dto.reactionTargetMessageID, let winning = messageIDByBackupID[targetID] {
        dto.reactionTargetMessageID = winning
      }
      let id = dto.id
      let predicate = #Predicate<Message> { $0.id == id }
      if let message = try modelContext.fetch(FetchDescriptor(predicate: predicate)).first, mergeBackupMetadata(into: message, from: dto) {
        merged += 1
      }
    }

    return (
      counts: PerTypeCounts(inserted: toInsert.count, merged: merged, skipped: skipped),
      messageIDByBackupID: messageIDByBackupID,
      skippedIncomingParents: skippedIncomingParents
    )
  }

  @discardableResult
  func batchInsertMessageRepeats(
    _ dtos: [MessageRepeatDTO],
    existingIDs: Set<UUID>,
    existingMessageIDs: Set<UUID>
  ) throws -> (inserted: Int, skipped: Int, affectedMessageIDs: Set<UUID>) {
    // Only pre-fetch parents that actually appear as a MessageRepeat.messageID;
    // on a large import the repeat set is orders of magnitude smaller than
    // the full envelope message set, so loading every message into the
    // context just to key a relationship map is wasted work.
    let referencedParentIDs = Set(dtos.map(\.messageID)).intersection(existingMessageIDs)
    let parentMessages = try fetchInChunks(keys: Array(referencedParentIDs)) { chunk in
      let predicate = #Predicate<Message> { chunk.contains($0.id) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    // Parent fetch can return more than one Message for the same id before save.
    let messagesByID = Dictionary(
      parentMessages.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )

    let result = insertUniqueWithParent(
      dtos,
      existingKeys: existingIDs,
      existingParentIDs: existingMessageIDs,
      parentID: \.messageID,
      key: \.id,
      construct: { MessageRepeat(dto: $0, message: messagesByID[$0.messageID]) }
    )
    return (result.inserted, result.skipped, result.affectedParentIDs)
  }

  /// Incoming: adopt a skipped parent's non-nil path onto an unknown local column,
  /// or promote a distinct path to `MessageRepeat`. Outgoing identical-path repeats stay.
  func mergeIncomingPathArrivals(
    skippedIncomingParents: [(localMessageID: UUID, dto: MessageDTO)],
    repeats: inout [MessageRepeatDTO],
    messageIDs: Set<UUID>
  ) throws -> (promoted: Int, skipped: Int, affectedMessageIDs: Set<UUID>) {
    let relevantIDs = Set(skippedIncomingParents.map(\.localMessageID)).union(Set(repeats.map(\.messageID)))
      .intersection(messageIDs)
    guard !relevantIDs.isEmpty else { return (0, 0, []) }

    let parents = try fetchInChunks(keys: Array(relevantIDs)) { chunk in
      let predicate = #Predicate<Message> { chunk.contains($0.id) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    let parentsByID = Dictionary(parents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    let existingRepeats = try fetchInChunks(keys: Array(relevantIDs)) { chunk in
      let predicate = #Predicate<MessageRepeat> { chunk.contains($0.messageID) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    var extrasByMessage: [UUID: Set<Data>] = [:]
    for existing in existingRepeats {
      extrasByMessage[existing.messageID, default: []].insert(existing.pathNodes)
    }

    var incomingIDs = Set<UUID>()
    var canonicalByMessage: [UUID: Data] = [:]
    for parent in parents where parent.direction == .incoming {
      incomingIDs.insert(parent.id)
      if let path = parent.pathNodes {
        canonicalByMessage[parent.id] = path
      }
    }

    var promoted = 0
    var skipped = 0
    var affectedMessageIDs = Set<UUID>()

    for skippedParent in skippedIncomingParents {
      let localID = skippedParent.localMessageID
      guard incomingIDs.contains(localID), let parent = parentsByID[localID] else { continue }
      let foreignPath = skippedParent.dto.pathNodes

      if parent.pathNodes == nil {
        if let foreignRSSI = skippedParent.dto.rssi, parent.rssi == nil {
          parent.rssi = foreignRSSI
        }
        if let foreignPath {
          parent.pathNodes = foreignPath
          parent.pathLength = skippedParent.dto.pathLength
          canonicalByMessage[localID] = foreignPath
          affectedMessageIDs.insert(localID)
        }
        continue
      }

      if foreignPath == parent.pathNodes {
        if let foreignRSSI = skippedParent.dto.rssi, parent.rssi == nil {
          parent.rssi = foreignRSSI
        }
        continue
      }

      guard let foreignPath, extrasByMessage[localID, default: []].insert(foreignPath).inserted else { continue }
      modelContext.insert(MessageRepeat(
        dto: MessageRepeatDTO(
          messageID: localID,
          receivedAt: skippedParent.dto.createdAt,
          pathNodes: foreignPath,
          pathLength: skippedParent.dto.pathLength,
          snr: skippedParent.dto.snr,
          rssi: skippedParent.dto.rssi,
          rxLogEntryID: nil
        ),
        message: parent
      ))
      promoted += 1
      affectedMessageIDs.insert(localID)
    }

    repeats.removeAll { repeatDTO in
      guard incomingIDs.contains(repeatDTO.messageID) else { return false }
      if let canonical = canonicalByMessage[repeatDTO.messageID],
         repeatDTO.pathNodes == canonical {
        if let parent = parentsByID[repeatDTO.messageID],
           parent.rssi == nil,
           let repeatRSSI = repeatDTO.rssi {
          parent.rssi = repeatRSSI
        }
        skipped += 1
        return true
      }
      if !extrasByMessage[repeatDTO.messageID, default: []].insert(repeatDTO.pathNodes).inserted {
        skipped += 1
        return true
      }
      return false
    }

    return (promoted, skipped, affectedMessageIDs)
  }

  @discardableResult
  func batchInsertReactions(
    _ dtos: [ReactionDTO],
    existingKeys: Set<String>,
    existingMessageIDs: Set<UUID>
  ) throws -> (inserted: Int, skipped: Int, affectedMessageIDs: Set<UUID>) {
    let result = insertUniqueWithParent(
      dtos,
      existingKeys: existingKeys,
      existingParentIDs: existingMessageIDs,
      parentID: \.messageID,
      key: { reactionKey(messageID: $0.messageID, senderName: $0.senderName, emoji: $0.emoji) },
      construct: Reaction.init(dto:)
    )
    return (result.inserted, result.skipped, result.affectedParentIDs)
  }

  @discardableResult
  func batchInsertRoomMessages(
    _ dtos: [RoomMessageDTO],
    existingKeys: Set<String>,
    existingSessionIDs: Set<UUID>
  ) throws -> (inserted: Int, skipped: Int, affectedSessionIDs: Set<UUID>) {
    let result = insertUniqueWithParent(
      dtos,
      existingKeys: existingKeys,
      existingParentIDs: existingSessionIDs,
      parentID: \.sessionID,
      key: { roomMessageKey(sessionID: $0.sessionID, deduplicationKey: $0.deduplicationKey) },
      construct: RoomMessage.init(dto:)
    )
    return (result.inserted, result.skipped, result.affectedParentIDs)
  }

  @discardableResult
  func batchInsertRemoteNodeSessions(
    _ dtos: [RemoteNodeSessionDTO],
    radioIDs: Set<UUID>
  ) throws -> (inserted: Int, skipped: Int, merged: Int, sessionIDsByKey: [String: UUID]) {
    var existingSessionsByKey = try fetchExistingRemoteNodeSessionsByKey(radioIDs: radioIDs)
    var sessionIDsByKey: [String: UUID] = [:]
    sessionIDsByKey.reserveCapacity(dtos.count)
    var inserted = 0
    var skipped = 0
    var merged = 0
    for dto in dtos {
      let key = remoteNodeSessionKey(radioID: dto.radioID, publicKey: dto.publicKey)
      if let existing = existingSessionsByKey[key] {
        if mergeBackupMetadata(into: existing, from: dto) {
          merged += 1
        }
        skipped += 1
        sessionIDsByKey[key] = existing.id
        continue
      }
      let session = RemoteNodeSession(dto: dto)
      // Restored sessions are never live BLE connections.
      session.isConnected = false
      modelContext.insert(session)
      existingSessionsByKey[key] = session
      sessionIDsByKey[key] = session.id
      inserted += 1
    }

    return (inserted, skipped, merged, sessionIDsByKey)
  }

  @discardableResult
  func batchInsertSavedTracePaths(
    _ dtos: [SavedTracePathDTO]
  ) throws -> (inserted: Int, skipped: Int, merged: Int) {
    guard !dtos.isEmpty else { return (0, 0, 0) }

    var inserted = 0
    var skipped = 0
    var merged = 0
    let radioIDArray = Array(Set(dtos.map(\.radioID)))
    let existingPaths = try fetchInChunks(keys: radioIDArray) { chunk in
      let predicate = #Predicate<SavedTracePath> { chunk.contains($0.radioID) }
      return try modelContext.fetch(FetchDescriptor(predicate: predicate))
    }
    var existingPathsByKey: [String: SavedTracePath] = [:]

    for path in existingPaths {
      let pathKey = savedTracePathKey(radioID: path.radioID, pathBytes: path.pathBytes, hashSize: path.hashSize)
      existingPathsByKey[pathKey] = path
    }

    // Run ids are globally unique (`TracePathRun.id` is `.unique`), so dedupe
    // store-wide, not per path: inserting a run whose id already exists
    // anywhere would upsert the existing row and silently relocate it under
    // a different path.
    var seenRunIDs = try Set(modelContext.fetch(FetchDescriptor<TracePathRun>()).map(\.id))

    for dto in dtos {
      let key = savedTracePathKey(radioID: dto.radioID, pathBytes: dto.pathBytes, hashSize: dto.hashSize)
      if let existingPath = existingPathsByKey[key] {
        skipped += 1
        var appendedRun = false

        for runDTO in dto.runs where !seenRunIDs.contains(runDTO.id) {
          let run = try TracePathRun(dto: runDTO)
          run.savedPath = existingPath
          modelContext.insert(run)
          seenRunIDs.insert(runDTO.id)
          appendedRun = true
        }

        if appendedRun {
          merged += 1
        }
        continue
      }

      let path = SavedTracePath(
        id: dto.id,
        radioID: dto.radioID,
        name: dto.name,
        pathBytes: dto.pathBytes,
        hashSize: dto.hashSize,
        createdDate: dto.createdDate
      )
      modelContext.insert(path)

      for runDTO in dto.runs {
        guard !seenRunIDs.contains(runDTO.id) else { continue }
        let run = try TracePathRun(dto: runDTO)
        run.savedPath = path
        modelContext.insert(run)
        seenRunIDs.insert(runDTO.id)
      }

      existingPathsByKey[key] = path
      inserted += 1
    }
    return (inserted, skipped, merged)
  }

  @discardableResult
  func batchInsertBlockedChannelSenders(
    _ dtos: [BlockedChannelSenderDTO],
    existingKeys: Set<String>
  ) throws -> (inserted: Int, skipped: Int) {
    insertUnique(
      dtos,
      existingKeys: existingKeys,
      key: { blockedChannelSenderKey(radioID: $0.radioID, name: $0.name) },
      construct: BlockedChannelSender.init(dto:)
    )
  }

  @discardableResult
  func batchInsertNodeStatusSnapshots(
    _ dtos: [NodeStatusSnapshotDTO],
    existingKeys: Set<String>,
    existingIDs: Set<UUID>,
    radioIDMapping: [UUID: UUID]
  ) throws -> (inserted: Int, skipped: Int) {
    let devices = try modelContext.fetch(FetchDescriptor<Device>())
    let validRadioIDs = Set(devices.map(\.radioID))
    var knownKeys = existingKeys
    var knownIDs = existingIDs
    var inserted = 0

    for incoming in dtos {
      guard !knownIDs.contains(incoming.id) else { continue }
      let owner: UUID?
      if let incomingOwner = incoming.selfRadioID {
        // A backup made before ghost reconciliation must not overwrite the adopted owner.
        guard let remapped = radioIDMapping[incomingOwner],
              validRadioIDs.contains(remapped) else { continue }
        owner = remapped
      } else {
        owner = nil
      }

      let key = nodeStatusSnapshotKey(
        nodePublicKey: incoming.nodePublicKey,
        timestamp: incoming.timestamp,
        selfRadioID: owner
      )
      guard knownKeys.insert(key).inserted else { continue }

      let snapshot = NodeStatusSnapshot(dto: incoming)
      snapshot.selfRadioID = owner
      modelContext.insert(snapshot)
      knownIDs.insert(incoming.id)
      inserted += 1
    }
    return (inserted, dtos.count - inserted)
  }

  @discardableResult
  func batchInsertDiscoveredNodes(
    _ dtos: [DiscoveredNodeDTO],
    existingKeys: Set<String>
  ) throws -> (inserted: Int, skipped: Int, dropped: Int) {
    // Sanitize first so oversized/corrupt rows never consume cap room or land in the store.
    var valid: [DiscoveredNodeDTO] = []
    var invalidSkipped = 0
    valid.reserveCapacity(dtos.count)
    for dto in dtos {
      guard let sanitized = sanitizeDiscoveredNodeForImport(dto) else {
        invalidSkipped += 1
        continue
      }
      valid.append(sanitized)
    }

    let (trimmed, dropped) = try trimDiscoveredNodesToCap(valid, existingKeys: existingKeys)
    var knownKeys = existingKeys
    var inserted = 0
    var skipped = invalidSkipped
    for dto in trimmed {
      let key = discoveredNodeKey(radioID: dto.radioID, publicKey: dto.publicKey)
      if !knownKeys.insert(key).inserted {
        skipped += 1
        continue
      }
      // Re-mint the surrogate id. Dedup is (radioID, publicKey); a backup id that collides
      // with a local row under a different publicKey would upsert via @Attribute(.unique).
      // No inbound foreign keys depend on DiscoveredNode.id.
      modelContext.insert(
        DiscoveredNode(
          id: UUID(),
          radioID: dto.radioID,
          publicKey: dto.publicKey,
          name: dto.name,
          typeRawValue: dto.typeRawValue,
          lastHeard: dto.lastHeard,
          lastAdvertTimestamp: dto.lastAdvertTimestamp,
          latitude: dto.latitude,
          longitude: dto.longitude,
          outPathLength: dto.outPathLength,
          outPath: dto.outPath,
          inboundHopCount: dto.inboundHopCount,
          inboundHopAdvertTimestamp: dto.inboundHopAdvertTimestamp
        )
      )
      inserted += 1
    }
    return (inserted, skipped, dropped)
  }

  /// Rejects rows whose public key is not protocol-sized; truncates name and out-path
  /// to protocol bounds so a crafted envelope cannot bloat the store under the row-count cap.
  /// Out-of-range lat/lon becomes (0,0) so restored rows are not plottable on the map.
  private func sanitizeDiscoveredNodeForImport(_ dto: DiscoveredNodeDTO) -> DiscoveredNodeDTO? {
    guard dto.publicKey.count == ProtocolLimits.publicKeySize else { return nil }
    let name = dto.name.utf8Prefix(maxBytes: ProtocolLimits.maxUsableNameBytes)
    let outPath: Data = if dto.outPath.count > ProtocolLimits.maxPathSize {
      Data(dto.outPath.prefix(ProtocolLimits.maxPathSize))
    } else {
      dto.outPath
    }
    let plottable = CLLocationCoordinate2D(latitude: dto.latitude, longitude: dto.longitude).isValidFix
    let latitude = plottable ? dto.latitude : 0
    let longitude = plottable ? dto.longitude : 0
    guard name != dto.name || outPath != dto.outPath
      || latitude != dto.latitude || longitude != dto.longitude else { return dto }
    return DiscoveredNodeDTO(
      id: dto.id,
      radioID: dto.radioID,
      publicKey: dto.publicKey,
      name: name,
      typeRawValue: dto.typeRawValue,
      lastHeard: dto.lastHeard,
      lastAdvertTimestamp: dto.lastAdvertTimestamp,
      latitude: latitude,
      longitude: longitude,
      outPathLength: dto.outPathLength,
      outPath: outPath,
      inboundHopCount: dto.inboundHopCount,
      inboundHopAdvertTimestamp: dto.inboundHopAdvertTimestamp
    )
  }

  /// Drops oldest-by-`lastHeard` incoming nodes past the per-radio cap. In-memory because
  /// the import batch is unsaved and `enforceDiscoveredNodeCap` cannot count pending inserts.
  /// Local committed rows always win. Duplicate keys may over-drop (safe: cap never exceeded).
  private func trimDiscoveredNodesToCap(
    _ dtos: [DiscoveredNodeDTO],
    existingKeys: Set<String>
  ) throws -> (trimmed: [DiscoveredNodeDTO], dropped: Int) {
    var newByRadio: [UUID: [DiscoveredNodeDTO]] = [:]
    for dto in dtos
      where !existingKeys.contains(discoveredNodeKey(radioID: dto.radioID, publicKey: dto.publicKey)) {
      newByRadio[dto.radioID, default: []].append(dto)
    }
    var dropped: Set<UUID> = []
    for (radioID, incoming) in newByRadio {
      let targetRadioID = radioID
      let committed = try modelContext.fetchCount(
        FetchDescriptor<DiscoveredNode>(predicate: #Predicate { $0.radioID == targetRadioID })
      )
      let room = max(0, Self.maxDiscoveredNodes - committed)
      guard incoming.count > room else { continue }
      let overflow = incoming.sorted { $0.lastHeard > $1.lastHeard }.dropFirst(room)
      dropped.formUnion(overflow.map(\.id))
    }
    guard !dropped.isEmpty else { return (dtos, 0) }
    return (dtos.filter { !dropped.contains($0.id) }, dropped.count)
  }
}
