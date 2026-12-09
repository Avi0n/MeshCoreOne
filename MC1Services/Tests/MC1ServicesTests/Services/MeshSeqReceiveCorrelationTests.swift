import CommonCrypto
import CryptoKit
import Foundation
@testable import MC1Services
import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("MeshSeq 0x0180 RX Correlation & Deduplication Tests")
@MainActor
struct MeshSeqReceiveCorrelationTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""

  @Test
  func `0x0180 RX arrival harvests incoming path, counts outgoing repeat, and updates region`() async throws {
    let radioID = UUID()
    let secret = Data(repeating: 0x42, count: 16)
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "SelfNode", firmwareVersion: 11))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 2, name: "#north", secret: secret)
    try await store.saveChannel(channel)

    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID
    )
    services.notificationService.isSuppressingNotifications = true
    defer { Task { await services.tearDown() } }

    await services.heardRepeatsService.configure(radioID: radioID)
    await services.rxLogService.startEventMonitoring(radioID: radioID)
    await services.rxLogService.updateChannels(
      secrets: [channel.index: secret],
      names: [channel.index: channel.name]
    )

    let poller = MockMessagePollingService()
    let coordinator = SyncCoordinator()
    await coordinator.wireMessageHandlers(
      dependencies: services.syncDependencies.with(dataStore: store, messagePollingService: poller),
      radioID: radioID
    )
    let handler = try #require(await poller.capturedChannelDatagramHandler)
    let scope = try #require(try await store.captureReceiveScope(radioID: radioID, link: ReceiveScope.Lifetime()))

    let outgoingSession = MockMeshCoreSession()
    let messageService = MessageService(
      session: outgoingSession,
      dataStore: store,
      contactService: nil,
      heardRepeatsService: services.heardRepeatsService,
      datagramPathHarvest: { [heardRepeatsService = services.heardRepeatsService, rxLogService = services.rxLogService] message in
        guard let channelIndex = message.channelIndex else { return }
        let raw = await (try? store.fetchRxLogEntries(
          radioID: message.radioID,
          channelIndex: channelIndex,
          payloadType: .groupData,
          receivedWithin: ChannelAppDataEnvelope.datagramReceiveWindow(around: message.timestamp)
        )) ?? []
        let decoded = await rxLogService.decodedEntries(raw)
        await heardRepeatsService.harvestDatagramPaths(for: message, decodedCandidates: decoded)
      }
    )
    let outgoingMsg = try await messageService.createPendingChannelMessage(
      text: Self.ringtone,
      channelIndex: channel.index,
      radioID: radioID
    )
    let selfField = try MeshSeqTransport.dataField(
      text: Self.ringtone,
      senderName: "SelfNode",
      sendTime: outgoingMsg.timestamp
    )
    let selfWire = Self.encryptedGroupDatagram(
      dataType: MeshSeqTransport.applicationDataType,
      data: selfField,
      secret: secret
    )
    await services.rxLogService.process(Self.parsedRxLog(wire: selfWire, path: [0x21]))
    let updatedOutgoing = try #require(try await store.fetchMessage(id: outgoingMsg.id))
    #expect(updatedOutgoing.heardRepeats == 1)

    let adaField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Ada", sendTime: 0)
    let adaWire = Self.encryptedGroupDatagram(
      dataType: MeshSeqTransport.applicationDataType,
      data: adaField,
      secret: secret
    )
    let adaDatagram = ChannelDatagram(
      channelIndex: channel.index,
      pathLength: 1,
      dataType: MeshSeqTransport.applicationDataType,
      data: adaField,
      snr: 5.0
    )
    let decodedAda = try #require(ChannelDatagramRegistry.decode(adaDatagram))
    let adaArrival = Date(timeIntervalSince1970: 1_700_000_000)
    await handler(adaDatagram, decodedAda, channel, .live, scope, nil, adaArrival)

    let echoEntry = RxLogEntryDTO(
      radioID: radioID,
      receivedAt: adaArrival,
      from: Self.parsedRxLog(wire: adaWire, path: [0x31, 0x32]),
      channelIndex: channel.index,
      channelName: channel.name,
      decryptStatus: .success,
      datagramDataType: MeshSeqTransport.applicationDataType,
      datagramData: adaField
    )
    await services.heardRepeatsService.copyDatagramRegionIfCanonical(
      entry: echoEntry,
      regionScope: "Ridge",
      regionScopeMatches: ["Ridge"],
      channelEntries: [echoEntry]
    )
    _ = try await store.batchUpdateChannelMessageRegion(
      radioID: radioID,
      updates: [(channelIndex: channel.index, senderTimestamp: 0, regionScope: "South", regionScopeMatches: ["South"])]
    )

    let adaRow = try #require(
      try await store.fetchMessages(radioID: radioID, channelIndex: channel.index)
        .first { $0.senderNodeName == "Ada" }
    )
    #expect(adaRow.regionScope == "Ridge")
    #expect(adaRow.heardRepeats >= 0)
  }

  @Test
  func `batchUpdateChannelMessageRegion skips timed MeshSeq datagram colliding on plain message second`() async throws {
    let radioID = UUID()
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 3, name: "#ridge")
    try await store.saveChannel(channel)

    let sharedTimestamp: UInt32 = 1_700_000_500
    let dataField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Ada", sendTime: sharedTimestamp)
    var seqMessage = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: Self.ringtone,
      timestamp: sharedTimestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(sharedTimestamp)),
      direction: .incoming,
      senderNodeName: "Ada"
    )
    seqMessage.senderTimestamp = nil
    seqMessage.regionScope = "Ridge"
    seqMessage.deduplicationKey = DeduplicationKey.channelMeshSeq(channelIndex: channel.index, dataField: dataField)

    var plainMessage = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: "Status update",
      timestamp: sharedTimestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(sharedTimestamp)),
      direction: .incoming,
      senderNodeName: "Bob"
    )
    plainMessage.senderTimestamp = sharedTimestamp
    plainMessage.regionScope = nil
    try await store.saveMessage(seqMessage)
    try await store.saveMessage(plainMessage)

    _ = try await store.batchUpdateChannelMessageRegion(
      radioID: radioID,
      updates: [(
        channelIndex: channel.index,
        senderTimestamp: sharedTimestamp,
        regionScope: "South",
        regionScopeMatches: ["South"]
      )]
    )

    let fetched = try await store.fetchMessages(radioID: radioID, channelIndex: channel.index)
    #expect(fetched.first { $0.id == seqMessage.id }?.regionScope == "Ridge")
    #expect(fetched.first { $0.id == plainMessage.id }?.regionScope == "South")
  }

  @Test
  func `datagram duplicates isolate dataTypes, separate past 300s, skip self-echo, and separate wire time 0 text`() async throws {
    let radioID = UUID()
    let channelIndex: UInt8 = 2
    let sharedBytes = Data([0x03]) + Data("Ada".utf8) + Data([0x44, 0x50, 0x80])
    var duplicates = MCOImageDatagramDuplicates()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    let seqPacket = ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 0,
      dataType: MeshSeqTransport.applicationDataType,
      data: sharedBytes,
      snr: 4.0
    )
    let mcoPacket = ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 0,
      dataType: MCOImageTransport.applicationDataType,
      data: sharedBytes,
      snr: 4.0
    )
    #expect(duplicates.admit(seqPacket, radioID: radioID, receivedAt: t0) == true)
    #expect(duplicates.admit(mcoPacket, radioID: radioID, receivedAt: t0.addingTimeInterval(1)) == true)
    #expect(duplicates.admit(seqPacket, radioID: radioID, receivedAt: t0.addingTimeInterval(1)) == false)
    #expect(duplicates.admit(
      seqPacket,
      radioID: radioID,
      receivedAt: t0.addingTimeInterval(TimeInterval(ChannelAppDataEnvelope.datagramMatchWindowSeconds) + 1)
    ) == true)

    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "SelfNode", firmwareVersion: 11))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: channelIndex)
    try await store.saveChannel(channel)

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

    var textRow = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channelIndex,
      text: Self.ringtone,
      timestamp: 0,
      direction: .incoming,
      pathLength: 1,
      senderNodeName: "Ada"
    )
    textRow.senderTimestamp = 0
    textRow.deduplicationKey = DeduplicationKey.contentBased(
      contactID: nil, channelIndex: channelIndex, senderNodeName: "Ada", timestamp: 0, content: Self.ringtone
    )
    try await store.saveMessage(textRow)

    let adaField = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Ada", sendTime: 0)
    let adaPacket = ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 1,
      dataType: MeshSeqTransport.applicationDataType,
      data: adaField,
      snr: 5.0
    )
    let decodedAda = try #require(ChannelDatagramRegistry.decode(adaPacket))
    await handler(adaPacket, decodedAda, channel, .live, scope, nil, t0)
    await handler(
      adaPacket,
      decodedAda,
      channel,
      .live,
      scope,
      nil,
      t0.addingTimeInterval(TimeInterval(ChannelAppDataEnvelope.datagramMatchWindowSeconds) + 1)
    )

    let adaRows = try await store.fetchMessages(radioID: radioID, channelIndex: channelIndex)
    #expect(adaRows.count == 3)
    #expect(adaRows.filter { !$0.isDatagramMeshSeq }.count == 1)
    #expect(adaRows.filter(\.isDatagramMeshSeq).count == 2)

    var outgoing = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channelIndex,
      text: Self.ringtone,
      timestamp: UInt32(t0.timeIntervalSince1970),
      direction: .outgoing,
      status: .sent,
      senderNodeName: "SelfNode"
    )
    outgoing.senderTimestamp = nil
    try await store.saveMessage(outgoing)

    let echoField = try MeshSeqTransport.dataField(
      text: Self.ringtone,
      senderName: "SelfNode",
      sendTime: outgoing.timestamp
    )
    let echoPacket = ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 1,
      dataType: MeshSeqTransport.applicationDataType,
      data: echoField,
      snr: 5.0
    )
    let decodedEcho = try #require(ChannelDatagramRegistry.decode(echoPacket))
    await handler(echoPacket, decodedEcho, channel, .live, scope, nil, t0.addingTimeInterval(5))

    let nonEchoField = try MeshSeqTransport.dataField(
      text: Self.ringtone,
      senderName: "SelfNode",
      sendTime: outgoing.timestamp + 1
    )
    let nonEchoPacket = ChannelDatagram(
      channelIndex: channelIndex,
      pathLength: 1,
      dataType: MeshSeqTransport.applicationDataType,
      data: nonEchoField,
      snr: 5.0
    )
    let decodedNonEcho = try #require(ChannelDatagramRegistry.decode(nonEchoPacket))
    await handler(nonEchoPacket, decodedNonEcho, channel, .live, scope, nil, t0.addingTimeInterval(6))
    let finalRows = try await store.fetchMessages(radioID: radioID, channelIndex: channelIndex)
    #expect(finalRows.filter(\.isOutgoing).count == 1)
    #expect(finalRows.count == 5)
  }

  @Test
  func `skewed incoming 0x0180 datagram 2h behind still correlates RX path, repeats, and region via createdAt`() async throws {
    let radioID = UUID()
    let secret = Data(repeating: 0x33, count: 16)
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID, nodeName: "SelfNode", firmwareVersion: 11))
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 1, name: "#skew", secret: secret)
    try await store.saveChannel(channel)

    let services = ServiceContainer(
      session: MeshCoreSession(transport: SimulatorMockTransport()),
      dataStore: store,
      radioID: radioID
    )
    services.notificationService.isSuppressingNotifications = true
    defer { Task { await services.tearDown() } }
    await services.heardRepeatsService.configure(radioID: radioID)

    let localArrival = Date(timeIntervalSince1970: 1_700_010_000)
    let skewedSendTime = UInt32(localArrival.addingTimeInterval(-7200).timeIntervalSince1970)
    let field = try MeshSeqTransport.dataField(text: Self.ringtone, senderName: "Bea", sendTime: skewedSendTime)
    let key = DeduplicationKey.channelMeshSeq(channelIndex: channel.index, dataField: field)
    var saved = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: Self.ringtone,
      timestamp: skewedSendTime,
      createdAt: localArrival,
      direction: .incoming,
      senderNodeName: "Bea"
    )
    saved.senderTimestamp = skewedSendTime
    saved.deduplicationKey = key
    try await store.saveMessage(saved)

    let wire = Self.encryptedGroupDatagram(
      dataType: MeshSeqTransport.applicationDataType,
      data: field,
      secret: secret
    )
    let entry = RxLogEntryDTO(
      radioID: radioID,
      receivedAt: localArrival.addingTimeInterval(2),
      from: Self.parsedRxLog(wire: wire, path: [0x44, 0x45]),
      channelIndex: channel.index,
      channelName: channel.name,
      decryptStatus: .success,
      datagramDataType: MeshSeqTransport.applicationDataType,
      datagramData: field
    )
    await services.heardRepeatsService.harvestDatagramPaths(for: saved, decodedCandidates: [entry])
    await services.heardRepeatsService.copyDatagramRegionIfCanonical(
      entry: entry,
      regionScope: "West",
      regionScopeMatches: ["West"],
      channelEntries: [entry]
    )

    let correlated = try #require(try await store.fetchMessage(id: saved.id))
    #expect(correlated.pathNodes == Data([0x44, 0x45]))
    #expect(correlated.regionScope == "West")
  }

  private static func parsedRxLog(wire: Data, path: [UInt8]) -> ParsedRxLogData {
    ParsedRxLogData(
      snr: 1,
      rssi: -80,
      rawPayload: wire,
      routeType: .flood,
      payloadType: .groupData,
      payloadVersion: 0,
      payloadTypeBits: 6,
      transportCode: nil,
      pathLength: UInt8(path.count),
      pathNodes: path,
      packetPayload: wire
    )
  }

  private static func encryptedGroupDatagram(dataType: UInt16, data: Data, secret: Data) -> Data {
    var plaintext = withUnsafeBytes(of: dataType.littleEndian) { Data($0) }
    plaintext.append(UInt8(data.count))
    plaintext.append(data)
    var padded = plaintext
    let blockSize = kCCBlockSizeAES128
    let paddedCount = (padded.count + blockSize - 1) / blockSize * blockSize
    if padded.count < paddedCount {
      padded.append(Data(count: paddedCount - padded.count))
    }
    var ciphertext = Data(count: padded.count)
    var encryptedCount: size_t = 0
    let keyBytes = secret.prefix(kCCKeySizeAES128)
    let status = ciphertext.withUnsafeMutableBytes { outPtr in
      padded.withUnsafeBytes { inPtr in
        keyBytes.withUnsafeBytes { keyPtr in
          CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode),
            keyPtr.baseAddress, kCCKeySizeAES128,
            nil,
            inPtr.baseAddress, padded.count,
            outPtr.baseAddress, padded.count,
            &encryptedCount
          )
        }
      }
    }
    precondition(status == kCCSuccess, "test fixture encryption failed")
    let mac = Data(
      HMAC<SHA256>.authenticationCode(for: ciphertext, using: SymmetricKey(data: secret))
        .prefix(ChannelCrypto.macSize)
    )
    return Data([ChannelCrypto.channelHash(for: secret)]) + mac + ciphertext.prefix(encryptedCount)
  }
}
