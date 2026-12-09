import CommonCrypto
import Foundation
@testable import MC1Services
import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("MeshSeq Send, Receive, & Cross-Cutting Integration Tests")
@MainActor
struct MeshSeqSendReceiveIntegrationTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
  private static let ringtoneTitle = "Nokia Tune"

  private static func buildTitledRingtone() throws -> String {
    let raw = try MeshSeqCodec.rawPayload(fromText: ringtone)
    var payload = Data(raw)
    payload[2] |= 0x10 // set extensions bit
    let titleBytes = Array("  \(ringtoneTitle)\n ".utf8)
    payload.append(7) // Type 7 message
    payload.append(UInt8(titleBytes.count))
    payload.append(contentsOf: titleBytes)
    return MeshSeqCodec.textPrefix + Base91.encode(payload)
  }

  enum SendPath: CaseIterable { case inline, pending, resend }

  @Test(arguments: SendPath.allCases)
  func `every channel send path emits 0x0180 datagram with 0x44 header`(path: SendPath) async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "Alice", firmwareVersion: 11))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 0, floodScope: .region("Alpha"))
    try await store.saveChannel(channel)

    let session = MockMeshCoreSession()
    let service = MessageService(session: session, dataStore: store, contactService: nil)
    let smartQuoted = " sq1:#fKAyc7W0pXd1Em&+\u{201C}uJPY\u{201D} "
    let existing = try await service.createPendingChannelMessage(
      text: smartQuoted,
      channelIndex: channel.index,
      radioID: radioID
    )

    switch path {
    case .inline:
      let (id, _) = try await service.sendChannelMessage(text: smartQuoted, channelIndex: channel.index, radioID: radioID)
      let saved = try #require(try await store.fetchMessage(id: id))
      #expect(saved.text == Self.ringtone)
      #expect(saved.isDatagramMeshSeq == true)
    case .pending:
      try await service.sendPendingChannelMessage(messageID: existing.id)
    case .resend:
      try await service.resendChannelMessage(messageID: existing.id)
    }

    let firstDataCall = try #require(await session.sendChannelDataInvocations.first)
    #expect(await session.sendChannelDataInvocations.count == 1)
    #expect(firstDataCall.dataType == MeshSeqTransport.applicationDataType)
    #expect(firstDataCall.floodScope == .scope(.region("Alpha")))
    #expect(await session.sendChannelMessageInvocations.isEmpty)
  }

  @Test
  func `channel send legacy fallback, admission bounds, rename preservation, and invalid rejection`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "救援隊", firmwareVersion: 11))
    try await store.saveChannel(.testChannel(radioID: radioID, index: 0))

    let session = MockMeshCoreSession()
    let service = MessageService(session: session, dataStore: store, contactService: nil)

    let text163 = MeshSeqCodec.textPrefix + Base91.encode(Self.playableBody(messageBytes: 138))
    let text164 = MeshSeqCodec.textPrefix + Base91.encode(Self.playableBody(messageBytes: 139))
    let pending163 = try await service.createPendingChannelMessage(text: text163, channelIndex: 0, radioID: radioID)
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "救援隊A", firmwareVersion: 11))
    try await service.sendPendingChannelMessage(messageID: pending163.id)
    #expect(await session.sendChannelDataInvocations.first?.payload.count == 163)
    #expect(try await store.fetchMessage(id: pending163.id)?.senderNodeName == "救援隊")

    await #expect(throws: MessageServiceError.self) {
      _ = try await service.createPendingChannelMessage(text: text164, channelIndex: 0, radioID: radioID)
    }

    let damaged = MeshSeqCodec.textPrefix + Base91.encode(Data([0x44, 0x50, 0x80]))
    _ = try await service.sendChannelMessage(text: damaged, channelIndex: 0, radioID: radioID)
    #expect(await session.sendChannelMessageInvocations.last?.text == damaged)

    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "Alice", firmwareVersion: 10))
    let (legacyID, _) = try await service.sendChannelMessage(text: Self.ringtone, channelIndex: 0, radioID: radioID)
    #expect(await session.sendChannelMessageInvocations.count == 2)
    let legacyMsg = try #require(try await store.fetchMessage(id: legacyID))
    #expect(legacyMsg.isDatagramMeshSeq == false)
    #expect(legacyMsg.isChannelMeshSeq == true)

    await #expect {
      _ = try await service.sendChannelMessage(text: text163, channelIndex: 0, radioID: radioID)
    } throws: { error in
      if case MessageServiceError.channelDataUnsupported = error { return true }
      return false
    }
  }

  @Test(arguments: [MeshCoreError.notConnected, .deviceError(code: 3)])
  func `queued channel MeshSeq parks on disconnect or TABLE_FULL and replays identically`(failure: MeshCoreError) async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "Radio", firmwareVersion: 11))
    try await store.saveChannel(.testChannel(radioID: radioID, index: 0))

    let firstSession = MockMeshCoreSession()
    await firstSession.setSendChannelDataError(failure)
    let firstService = MessageService(
      session: firstSession, dataStore: store, contactService: nil,
      config: .init(poolBackoff: .init(attemptCap: 0))
    )
    let queued = try await firstService.createPendingChannelMessage(text: Self.ringtone, channelIndex: 0, radioID: radioID)
    let shiftedEnqueueTimestamp = queued.timestamp &- 5
    try await store.updateMessageTimestamp(id: queued.id, timestamp: shiftedEnqueueTimestamp)
    let envelope = ChannelMessageEnvelope(
      messageID: queued.id, channelIndex: 0, isResend: false,
      messageText: queued.text, messageTimestamp: shiftedEnqueueTimestamp, localNodeName: "Radio"
    )
    _ = try await store.insertPendingSendAssigningSequence(PendingSendDTO(envelope: envelope, radioID: radioID))

    let firstQueue = ChatSendQueueService(
      radioID: radioID, dataStore: store, messageService: firstService,
      channelService: ChannelService(session: firstSession, dataStore: store, rxLogService: nil),
      reactionService: ReactionService()
    )
    await firstQueue.hydrate()
    try await waitUntil("MeshSeq datagram should hit failing transport") {
      await !firstSession.sendChannelDataInvocations.isEmpty
    }
    await firstQueue.shutdown()
    await firstQueue.awaitDrainCompletion()
    #expect(try await store.hasPendingSend(messageID: queued.id))
    let parkedAttemptTimestamp = try #require(try await store.fetchMessage(id: queued.id)?.timestamp)
    #expect(parkedAttemptTimestamp != shiftedEnqueueTimestamp)

    let replaySession = MockMeshCoreSession()
    let replayService = MessageService(session: replaySession, dataStore: store, contactService: nil)
    let replayEvents = replayService.statusEvents()
    let replayQueue = ChatSendQueueService(
      radioID: radioID, dataStore: store, messageService: replayService,
      channelService: ChannelService(session: replaySession, dataStore: store, rxLogService: nil),
      reactionService: ReactionService()
    )
    await replayQueue.hydrate()
    await replayQueue.awaitDrainCompletion()
    await replayQueue.shutdown()
    let firstPayload = try #require(await firstSession.sendChannelDataInvocations.first?.payload)
    let replayPayload = try #require(await replaySession.sendChannelDataInvocations.first?.payload)
    #expect(replayPayload == firstPayload)
    let decodedReplay = try #require(MeshSeqTransport.decode(ChannelDatagram(
      channelIndex: 0,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: replayPayload,
      snr: 0
    )))
    #expect(decodedReplay.sendTime == parkedAttemptTimestamp)
    let settled = try #require(try await store.fetchMessage(id: queued.id))
    #expect(settled.status == .sent)
    #expect(settled.timestamp == parkedAttemptTimestamp)
    #expect(try await store.hasPendingSend(messageID: queued.id) == false)

    let recordedReplayEvents = await replayService.drainStatusEvents(replayEvents)
    #expect(recordedReplayEvents.contains {
      if case let .statusResolved(id, .sent, nil, timestampUpdated) = $0 {
        return id == queued.id && timestampUpdated == true
      }
      return false
    })
  }

  @Test
  func `direct message and room server canonicalize standalone sq1 on wire and reject invalid`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let contact = ContactDTO.testContact(radioID: radioID, name: "Bob")
    try await store.saveContact(contact)

    let session = MockMeshCoreSession()
    await session.setCurrentSelfInfo(.testSelfInfo())
    let ackCode = Data([0x01, 0x02, 0x03, 0x04])
    await session.setWaitForEventResult(.acknowledgement(code: ackCode))
    let service = MessageService(session: session, dataStore: store, contactService: nil)

    let smartQuoted = " sq1:#fKAyc7W0pXd1Em&+\u{201C}uJPY\u{201D} "
    _ = try await service.sendDirectMessage(text: smartQuoted, to: contact)
    _ = try await service.sendMessageWithRetry(text: smartQuoted, to: contact)
    let dmWireCalls = await session.sendMessageInvocations
    #expect(dmWireCalls.count == 2)
    #expect(dmWireCalls.allSatisfy { $0.text == Self.ringtone })

    let damaged = MeshSeqCodec.textPrefix + Base91.encode(Data([0x44, 0x50, 0x80]))
    let plainDM = try await service.createPendingMessage(text: damaged, to: contact)
    #expect(plainDM.text == damaged)

    let oversized = MeshSeqCodec.textPrefix + Base91.encode(Self.playableBody(messageBytes: 200))
    await #expect {
      _ = try await service.createPendingMessage(text: oversized, to: contact)
    } throws: { error in
      if case MessageServiceError.messageTooLong = error { return true }
      return false
    }

    let room = RemoteNodeSessionDTO(
      radioID: radioID,
      publicKey: Data(repeating: 0x61, count: 32),
      name: "Room",
      role: .roomServer,
      permissionLevel: .readWrite
    )
    try await store.saveRemoteNodeSessionDTO(room)
    let remoteNodeService = RemoteNodeService(session: session, dataStore: store, keychainService: KeychainService())
    let roomService = RoomServerService(
      session: session, remoteNodeService: remoteNodeService, dataStore: store, radioID: radioID
    )
    await session.setSendMessageWithRetryResult(.success(MessageSentInfo(route: 0, expectedAck: ackCode, suggestedTimeoutMs: 5000)))
    let posted = try await roomService.postMessage(sessionID: room.id, text: smartQuoted)
    #expect(posted.text == Self.ringtone)
    try await waitUntil("Room postMessage background Task should transmit") {
      await !session.sendMessageWithRetryInvocations.isEmpty
    }
    #expect(await session.sendMessageWithRetryInvocations.first?.text == Self.ringtone)

    let plainRoom = try await roomService.postMessage(sessionID: room.id, text: damaged)
    #expect(plainRoom.text == damaged)
    await #expect {
      _ = try await roomService.postMessage(sessionID: room.id, text: oversized)
    } throws: { error in
      if case MessageServiceError.messageTooLong = error { return true }
      return false
    }
  }

  @Test
  func `datagram receive persists deduplicates and indexes untimed reactions`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "SelfNode", firmwareVersion: 11))
    let initialChannel = ChannelDTO.testChannel(radioID: radioID, index: 2)
    try await store.saveChannel(initialChannel)
    let channel = try #require(try await store.fetchChannel(radioID: radioID, index: initialChannel.index))

    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID
    )
    services.notificationService.isSuppressingNotifications = true
    defer { Task { await services.tearDown() } }

    let poller = MockMessagePollingService()
    let coordinator = SyncCoordinator()
    await coordinator.wireMessageHandlers(
      dependencies: services.syncDependencies.with(dataStore: store, messagePollingService: poller),
      radioID: radioID
    )

    let payload = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "", sendTime: 0)
    let packet = ChannelDatagram(
      channelIndex: channel.index,
      pathLength: 1,
      dataType: MeshSeqTransport.applicationDataType,
      data: payload,
      snr: 5.5
    )
    let decoded = try #require(ChannelDatagramRegistry.decode(packet))
    let handler = try #require(await poller.capturedChannelDatagramHandler)
    let scope = try #require(try await store.captureReceiveScope(radioID: radioID, link: ReceiveScope.Lifetime()))

    let arrival = Date()
    await handler(packet, decoded, channel, .live, scope, nil, arrival)
    await handler(packet, decoded, channel, .live, scope, nil, arrival.addingTimeInterval(2))

    let messages = try await store.fetchMessages(radioID: radioID, channelIndex: channel.index)
    #expect(messages.count == 1)
    let saved = try #require(messages.first)
    #expect(saved.isDatagramMeshSeq == true)
    #expect(saved.senderNodeName?.isEmpty == true)
    #expect(saved.channelDatagramDataField == payload)
    #expect(!saved.hasWireSendTime)
    #expect(saved.deduplicationKey == DeduplicationKey.channelMeshSeq(channelIndex: channel.index, dataField: payload))

    let clock = UInt32(arrival.timeIntervalSince1970)
    let timedPayload = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "Bea", sendTime: clock)
    let timedPacket = ChannelDatagram(
      channelIndex: channel.index,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: timedPayload,
      snr: 4.0
    )
    let decodedTimed = try #require(ChannelDatagramRegistry.decode(timedPacket))
    await handler(timedPacket, decodedTimed, channel, .live, scope, nil, arrival)
    let timedRow = try #require(try await store.fetchMessages(radioID: radioID, channelIndex: channel.index).first { $0.senderNodeName == "Bea" })
    #expect(timedRow.timestamp == clock)
    #expect(timedRow.senderTimestamp == nil)
    #expect(timedRow.hasWireSendTime)
    #expect(timedRow.channelDatagramDataField == timedPayload)

    // Cross-cutting behavior
    let buildInputs = MessageBuildInputs(
      messageID: saved.id,
      previewState: .idle,
      loadedPreview: nil,
      cachedURL: URL(string: "https://example.com"),
      isInlineImageURL: false,
      hasInlineImageRef: false,
      hasPreviewImageRef: false,
      hasPreviewIconRef: false,
      imageIsGIF: false,
      formattedText: nil,
      baseColor: .incoming,
      formattedPath: nil,
      senderResolution: NodeNameResolution(displayName: "", matchKind: .unresolved),
      showTimestamp: false,
      showDirectionGap: false,
      showSenderName: false,
      showNewMessagesDivider: false
    )
    let item = MessageFragmentBuilder.makeItem(
      for: saved,
      inputs: buildInputs,
      envInputs: .default
    )
    #expect(item.content.contains { if case .meshSeq = $0 { true } else { false } })
    #expect(item.shouldRequestPreviewFetch == false)
    #expect(MessageLanguageDetector.dominantLanguage(for: Self.ringtone) == .undetermined)

    let query = ChatSearchQuery(rawQuery: "fKAyc7")
    #expect(query.matches(rawText: Self.ringtone, senderName: "Alice") == false)
    let titled = try Self.buildTitledRingtone()
    #expect(ChatSearchQuery.normalizeSearchableText(titled) == "♪ \(Self.ringtoneTitle)")
    #expect(NotificationService.arrivalBody(messageText: titled, senderName: "") == "♪ \(Self.ringtoneTitle)")
    #expect(NotificationService.arrivalBody(messageText: titled, senderName: "Ada") == "Ada: ♪ \(Self.ringtoneTitle)")
    #expect(NotificationService.arrivalBody(messageText: Self.ringtone, senderName: nil) == "Music sequence")

    let rule = TextRulesPreference.Rule(phrase: "fKAyc7", lookIn: .message, match: .contains)
    let senderRule = TextRulesPreference.Rule(phrase: "fKAyc7", lookIn: .sender, match: .contains)
    var pref = TextRulesPreference()
    pref.append(rule)
    pref.append(senderRule)
    #expect(pref.firstMatch(body: Self.ringtone, sender: "Alice") == nil)
    #expect(pref.firstMatch(body: Self.ringtone, sender: "fKAyc7") != nil)

    // Untimed reaction indexing with non-empty sender
    let alicesField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Alice", sendTime: 0)
    let aliceDatagram = ChannelDatagram(
      channelIndex: channel.index,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: alicesField,
      snr: 4.0
    )
    let decodedAlice = try #require(ChannelDatagramRegistry.decode(aliceDatagram))
    await handler(aliceDatagram, decodedAlice, channel, .live, scope, nil, arrival.addingTimeInterval(5))
    let aliceRow = try #require(try await store.fetchMessages(radioID: radioID, channelIndex: channel.index).first { $0.senderNodeName == "Alice" })
    let reactionTarget = try #require(aliceRow.channelReactionTarget(localNodeName: "SelfNode"))
    #expect(reactionTarget.senderName == "Alice")
    #expect(reactionTarget.messageHash == ReactionParser.generateUntimedHash(alicesField))
    #expect(saved.channelReactionTarget(localNodeName: nil) == nil)

    let seqReactionText = "@[Alice]👍\n\(reactionTarget.messageHash)"
    let consumed = await coordinator.handleChannelReaction(
      text: seqReactionText,
      channelIndex: channel.index,
      senderNodeName: "Bea",
      selfNodeName: "SelfNode",
      radioID: radioID,
      dependencies: services.syncDependencies
    )
    #expect(consumed)
    #expect(try await store.fetchReactions(for: aliceRow.id).count == 1)

    let colonSender = "Peer:名"
    let colonField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: colonSender, sendTime: 0)
    let colonDatagram = ChannelDatagram(
      channelIndex: channel.index,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: colonField,
      snr: 4.0
    )
    let decodedColon = try #require(ChannelDatagramRegistry.decode(colonDatagram))
    var colonRulePref = TextRulesPreference()
    colonRulePref.setSelection(.all, for: TextRulesPreference.channelKind(isPublic: channel.isPublicChannel, name: channel.name))
    colonRulePref.append(TextRulesPreference.Rule(phrase: colonSender, lookIn: .sender, match: .wholeField))
    await handler(colonDatagram, decodedColon, channel, .live, scope, colonRulePref, arrival.addingTimeInterval(10))
    let postRuleRows = try await store.fetchMessages(radioID: radioID, channelIndex: channel.index)
    #expect(!postRuleRows.contains { $0.senderNodeName == colonSender })

    var emptyRulePref = TextRulesPreference()
    emptyRulePref.setSelection(.all, for: TextRulesPreference.channelKind(isPublic: channel.isPublicChannel, name: channel.name))
    emptyRulePref.append(TextRulesPreference.Rule(phrase: "Blocked", lookIn: .message, match: .contains))
    let emptyFrame = ChannelMessage(
      channelIndex: channel.index,
      pathLength: 0,
      textType: MeshTextType.plain.rawValue,
      senderTimestamp: Date(timeIntervalSince1970: 0),
      text: Self.ringtone,
      snr: 4.0
    )
    let suppressed = try await store.shouldSuppressChannelMessage(
      saved,
      frame: emptyFrame,
      datagramFields: (sender: "", body: Self.ringtone),
      channel: channel,
      scope: scope,
      preference: emptyRulePref
    )
    #expect(suppressed == false)
  }

  @Test
  func `user resend changes the send time and a retry keeps it`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "Alice", firmwareVersion: 11))
    try await store.saveChannel(.testChannel(radioID: radioID, index: 0))
    let session = MockMeshCoreSession()
    let service = MessageService(session: session, dataStore: store, contactService: nil)
    let pending = try await service.createPendingChannelMessage(
      text: Self.ringtone,
      channelIndex: 0,
      radioID: radioID
    )
    let stored = pending.timestamp
    try await store.updateMessageTimestamp(id: pending.id, timestamp: stored)
    let now = Date(timeIntervalSince1970: TimeInterval(stored))
    let resent = try #require(MessageService.meshSeqAirTime(
      for: pending,
      preserveStored: false,
      bumpOnCollision: true,
      now: now
    ))
    #expect(resent == stored &+ 1)
    let retried = try #require(MessageService.meshSeqAirTime(
      for: pending,
      preserveStored: true,
      bumpOnCollision: true,
      now: now
    ))
    #expect(retried == stored)

    try await service.sendPendingChannelMessage(messageID: pending.id)
    let first = try #require(await session.sendChannelDataInvocations.first?.payload)
    let decodedFirst = try #require(MeshSeqTransport.decode(ChannelDatagram(
      channelIndex: 0, pathLength: 0, dataType: MeshSeqTransport.applicationDataType, data: first, snr: 0
    )))
    try await service.resendChannelMessage(messageID: pending.id, preserveTimestamp: true)
    let retry = try #require(await session.sendChannelDataInvocations.last?.payload)
    #expect(retry == first)
    let bumpBase = decodedFirst.sendTime
    let refreshed = try #require(await store.fetchMessage(id: pending.id))
    let expectedBumpedTime = try #require(MessageService.meshSeqAirTime(
      for: refreshed,
      preserveStored: false,
      bumpOnCollision: true,
      now: Date(timeIntervalSince1970: TimeInterval(bumpBase))
    ))
    #expect(expectedBumpedTime == bumpBase &+ 1)
    try await service.resendChannelMessage(messageID: pending.id, preserveTimestamp: false)
    let again = try #require(await session.sendChannelDataInvocations.last?.payload)
    let decodedAgain = try #require(MeshSeqTransport.decode(ChannelDatagram(
      channelIndex: 0, pathLength: 0, dataType: MeshSeqTransport.applicationDataType, data: again, snr: 0
    )))
    #expect(decodedAgain.sendTime > bumpBase)
    let saved = try #require(try await store.fetchMessage(id: pending.id))
    #expect(saved.channelDatagramDataField == again)
  }

  @Test
  func `enqueueReaction uses DB airTime T1, resend queue preserves/bumps, timed datagrams persist separately, and self-mentions isolate`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let longDirtyName = "Alice " + String(repeating: "X", count: 40)
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: longDirtyName, firmwareVersion: 11))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 0)
    try await store.saveChannel(channel)

    // Stale target DTO with T0 still hashes against committed T1 when enqueueing reaction.
    let session = MockMeshCoreSession()
    let service = MessageService(session: session, dataStore: store, contactService: nil)
    let created = try await service.createPendingChannelMessage(text: Self.ringtone, channelIndex: 0, radioID: radioID)
    #expect(created.senderNodeName == MeshSeqTextCleaner.cleanName(longDirtyName))
    let shiftedT0 = created.timestamp &- 10
    try await store.updateMessageTimestamp(id: created.id, timestamp: shiftedT0)
    var staleTarget = created
    staleTarget.timestamp = shiftedT0

    let sendEvents = service.statusEvents()
    try await service.sendPendingChannelMessage(messageID: created.id)
    let committed = try #require(try await store.fetchMessage(id: created.id))
    #expect(committed.timestamp != shiftedT0)
    let recordedSendEvents = await service.drainStatusEvents(sendEvents)
    #expect(recordedSendEvents.contains {
      if case let .statusResolved(id, .sent, nil, true) = $0 {
        return id == created.id
      }
      return false
    })

    let queue = ChatSendQueueService(
      radioID: radioID,
      dataStore: store,
      messageService: service,
      channelService: ChannelService(session: session, dataStore: store, rxLogService: nil),
      reactionService: ReactionService()
    )
    let reaction = try #require(await queue.enqueueReaction(to: staleTarget, emoji: "👍", senderName: committed.senderNodeName ?? ""))
    let expectedTarget = try #require(committed.channelReactionTarget(localNodeName: nil))
    let parsedReaction = try #require(ReactionParser.parse(reaction.text))
    #expect(parsedReaction.messageHash == expectedTarget.messageHash)
    await queue.awaitDrainCompletion()
    await queue.shutdown()

    // Two timed datagrams from Bea at clock & clock+1 both persist; skewed non-zero sendTime keeps hasWireSendTime.
    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID
    )
    services.notificationService.isSuppressingNotifications = true
    defer { Task { await services.tearDown() } }
    let poller = MockMessagePollingService()
    let coordinator = SyncCoordinator()
    await coordinator.wireMessageHandlers(
      dependencies: services.syncDependencies.with(dataStore: store, messagePollingService: poller),
      radioID: radioID
    )
    let handler = try #require(await poller.capturedChannelDatagramHandler)
    let scope = try #require(try await store.captureReceiveScope(radioID: radioID, link: ReceiveScope.Lifetime()))
    let clock = UInt32(Date().timeIntervalSince1970) - 120
    for sendTime in [clock, clock + 1] {
      let data = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "Bea", sendTime: sendTime)
      let pkt = ChannelDatagram(channelIndex: 0, pathLength: 0, dataType: MeshSeqTransport.applicationDataType, data: data, snr: 4)
      let dec = try #require(ChannelDatagramRegistry.decode(pkt))
      await handler(pkt, dec, channel, .live, scope, nil, Date())
    }
    let beaRows = try await store.fetchMessages(radioID: radioID, channelIndex: 0).filter { $0.senderNodeName == "Bea" }
    #expect(beaRows.count == 2)

    let futureSkewTime = UInt32(Date().timeIntervalSince1970) + 7200
    let skewedField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Skew", sendTime: futureSkewTime)
    let skewedPkt = ChannelDatagram(
      channelIndex: 0, pathLength: 0, dataType: MeshSeqTransport.applicationDataType, data: skewedField, snr: 4
    )
    let decodedSkew = try #require(ChannelDatagramRegistry.decode(skewedPkt))
    await handler(skewedPkt, decodedSkew, channel, .live, scope, nil, Date())
    let skewRow = try #require(try await store.fetchMessages(radioID: radioID, channelIndex: 0).first { $0.senderNodeName == "Skew" })
    #expect(skewRow.timestampCorrected == true)
    #expect(skewRow.hasWireSendTime == true)
    #expect(skewRow.channelDatagramDataField == skewedField)

    // Self-mention isolation on mixed prose after rewiring coordinator with live selfNodeName.
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "SelfNode", firmwareVersion: 11))
    await coordinator.wireMessageHandlers(
      dependencies: services.syncDependencies.with(dataStore: store, messagePollingService: poller),
      radioID: radioID
    )
    let selfHandler = try #require(await poller.capturedChannelMessageHandler)

    let cleanMentionFrame = ChannelMessage(
      channelIndex: 0, pathLength: 0, textType: MeshTextType.plain.rawValue,
      senderTimestamp: Date(timeIntervalSince1970: TimeInterval(clock)),
      text: "Alice: @[SelfNode] check \(Self.ringtone)",
      snr: 4
    )
    await selfHandler(cleanMentionFrame, channel, .live, scope, nil, Date())
    let mentionRow = try #require(try await store.fetchMessages(radioID: radioID, channelIndex: 0).first {
      $0.text.contains("@[SelfNode]") && $0.text.contains(Self.ringtone)
    })
    #expect(mentionRow.containsSelfMention == true)

    let mentionRaw = try MeshSeqCodec.rawPayload(fromText: Self.ringtone)
    var titledMentionPayload = Data(mentionRaw)
    titledMentionPayload[2] |= 0x10
    let titleBytes = Array("@[SelfNode]".utf8)
    titledMentionPayload.append(7)
    titledMentionPayload.append(UInt8(titleBytes.count))
    titledMentionPayload.append(contentsOf: titleBytes)
    let mentionEmbeddedSong = MeshSeqCodec.textPrefix + Base91.encode(titledMentionPayload)
    let shieldedFrame = ChannelMessage(
      channelIndex: 0, pathLength: 0, textType: MeshTextType.plain.rawValue,
      senderTimestamp: Date(timeIntervalSince1970: TimeInterval(clock + 10)),
      text: "Alice: listen \(mentionEmbeddedSong)",
      snr: 4
    )
    await selfHandler(shieldedFrame, channel, .live, scope, nil, Date())
    let shieldedRow = try #require(try await store.fetchMessages(radioID: radioID, channelIndex: 0).first {
      $0.text.contains(mentionEmbeddedSong)
    })
    #expect(shieldedRow.containsSelfMention == false)

    // SyncCoordinator cleans dirty MeshSeq datagram sender names for notifications and collapses empty-after-clean to nil.
    let datagramData = try MeshSeqTransport.dataField(
      text: Self.ringtone,
      senderName: "  \u{202E}Bob Name  ",
      sendTime: 0
    )
    let datagramKey = DeduplicationKey.channelMeshSeq(channelIndex: channel.index, dataField: datagramData)
    var dirtyDatagramDTO = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: Self.ringtone,
      direction: .incoming,
      senderNodeName: "  \u{202E}Bob Name  "
    )
    dirtyDatagramDTO.deduplicationKey = datagramKey

    var emptyAfterCleanDTO = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: Self.ringtone,
      direction: .incoming,
      senderNodeName: "  \u{202E}\u{FEFF}\u{200E}\u{001F}  "
    )
    emptyAfterCleanDTO.deduplicationKey = datagramKey
    let plainChannelDTO = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: "hello",
      direction: .incoming,
      senderNodeName: "  \u{202E}Bob Name  "
    )
    let cleanedNotification = SyncCoordinator.notificationSenderName(for: dirtyDatagramDTO)
    #expect(cleanedNotification == "Bob Name")
    #expect(SyncCoordinator.notificationSenderName(for: emptyAfterCleanDTO) == nil)
    #expect(SyncCoordinator.notificationSenderName(for: plainChannelDTO) == "  \u{202E}Bob Name  ")
    #expect(NotificationService.arrivalBody(messageText: Self.ringtone, senderName: cleanedNotification) == "Bob Name: Music sequence")
    #expect(NotificationService.arrivalBody(messageText: "listen \(Self.ringtone)", senderName: cleanedNotification) == "Bob Name: listen ♪ Music sequence")
  }

  private static func playableBody(messageBytes: Int) -> Data {
    let lengthBytes: [UInt8] = messageBytes < 128
      ? [UInt8(messageBytes)]
      : [0x80 | UInt8(messageBytes & 0x7F), UInt8(messageBytes >> 7)]
    return Data([0x44, 0x50, 0x11, 60, 81, 1, 0x08, 0x07]) + lengthBytes + Data(repeating: 0x78, count: messageBytes)
  }
}
