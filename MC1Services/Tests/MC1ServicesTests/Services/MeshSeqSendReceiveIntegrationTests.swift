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
    let smartQuoted = " sq1:#fKAyc 7W0pXd\n1Em&+\u{201C}uJPY\u{201D} "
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

    let msg146 = Data(repeating: 0x78, count: 146)
    let text163 = MeshSeqCodec.textPrefix + Base91.encode(
      Data([0x44, 0x50, 0x10, 0x07, 0x80 | UInt8(146 & 0x7F), UInt8(146 >> 7)]) + msg146
    )
    let msg147 = Data(repeating: 0x78, count: 147)
    let text164 = MeshSeqCodec.textPrefix + Base91.encode(
      Data([0x44, 0x50, 0x10, 0x07, 0x80 | UInt8(147 & 0x7F), UInt8(147 >> 7)]) + msg147
    )
    let pending163 = try await service.createPendingChannelMessage(text: text163, channelIndex: 0, radioID: radioID)
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "救援隊A", firmwareVersion: 11))
    try await service.sendPendingChannelMessage(messageID: pending163.id)
    #expect(await session.sendChannelDataInvocations.first?.payload.count == 163)
    #expect(try await store.fetchMessage(id: pending163.id)?.senderNodeName == "救援隊")

    await #expect(throws: MessageServiceError.self) {
      _ = try await service.createPendingChannelMessage(text: text164, channelIndex: 0, radioID: radioID)
    }

    for bad in ["sq1:invalid\\", "sq1:invalid!"] {
      await #expect(throws: (any Error).self) {
        _ = try await service.sendChannelMessage(text: bad, channelIndex: 0, radioID: radioID)
      }
    }
    #expect(await session.sendChannelMessageInvocations.isEmpty)

    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "Alice", firmwareVersion: 10))
    let (legacyID, _) = try await service.sendChannelMessage(text: Self.ringtone, channelIndex: 0, radioID: radioID)
    #expect(await session.sendChannelMessageInvocations.count == 1)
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
    let envelope = ChannelMessageEnvelope(
      messageID: queued.id, channelIndex: 0, isResend: false,
      messageText: queued.text, messageTimestamp: queued.timestamp, localNodeName: "Radio"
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

    let replaySession = MockMeshCoreSession()
    let replayService = MessageService(session: replaySession, dataStore: store, contactService: nil)
    let replayQueue = ChatSendQueueService(
      radioID: radioID, dataStore: store, messageService: replayService,
      channelService: ChannelService(session: replaySession, dataStore: store, rxLogService: nil),
      reactionService: ReactionService()
    )
    await replayQueue.hydrate()
    await replayQueue.awaitDrainCompletion()
    await replayQueue.shutdown()
    #expect(await replaySession.sendChannelDataInvocations.first?.payload == firstSession.sendChannelDataInvocations.first?.payload)
    #expect(try await store.fetchMessage(id: queued.id)?.status == .sent)
    #expect(try await store.hasPendingSend(messageID: queued.id) == false)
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

    let smartQuoted = " sq1:#fKAyc 7W0pXd\n1Em&+\u{201C}uJPY\u{201D} "
    _ = try await service.sendDirectMessage(text: smartQuoted, to: contact)
    _ = try await service.sendMessageWithRetry(text: smartQuoted, to: contact)
    let dmWireCalls = await session.sendMessageInvocations
    #expect(dmWireCalls.count == 2)
    #expect(dmWireCalls.allSatisfy { $0.text == Self.ringtone })

    await #expect(throws: MeshSeqCodecError.self) {
      _ = try await service.createPendingMessage(text: "sq1:invalid\\", to: contact)
    }

    let oversized = MeshSeqCodec.textPrefix + Base91.encode(Data([0x44, 0x50, 0x01, 60, 4, 127]) + Data(repeating: 0x0B, count: 130))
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

    await #expect(throws: MeshSeqCodecError.self) {
      _ = try await roomService.postMessage(sessionID: room.id, text: "sq1:invalid\\")
    }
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

    let payload = try MeshSeqTransport.encode(text: Self.ringtone, senderName: "")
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
    let alicesField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Alice")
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
    let colonField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: colonSender)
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
}
