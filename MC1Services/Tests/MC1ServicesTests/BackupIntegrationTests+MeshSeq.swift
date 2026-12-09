import Foundation
@testable import MC1Services
import Testing

extension BackupIntegrationTests {
  private static let meshSeqRingtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""

  private func makeMeshSeqIncoming(
    id: UUID = UUID(),
    radioID: UUID,
    channelIndex: UInt8,
    senderName: String,
    deduplicationKey: String,
    pathNodes: Data?,
    pathLength: UInt8,
    timestamp: UInt32 = 1_700_000_000
  ) -> MessageDTO {
    var message = MessageDTO.testChannelMessage(
      id: id,
      radioID: radioID,
      channelIndex: channelIndex,
      text: Self.meshSeqRingtone,
      timestamp: timestamp,
      direction: .incoming,
      pathLength: pathLength,
      senderNodeName: senderName
    )
    message.senderTimestamp = 0
    message.deduplicationKey = deduplicationKey
    message.pathNodes = pathNodes
    return message
  }

  @Test
  func `MeshSeq outgoing and incoming datagrams survive backup export and import round-trip`() async throws {
    let radioID = UUID()
    let source = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 1, name: "#music")
    try await source.saveChannel(channel)

    let emptySenderField = try MeshSeqTransport.dataField(text: Self.meshSeqRingtone, senderName: "", sendTime: 0)
    let incomingKey = DeduplicationKey.channelMeshSeq(channelIndex: channel.index, dataField: emptySenderField)
    let incoming = makeMeshSeqIncoming(
      radioID: radioID,
      channelIndex: channel.index,
      senderName: "",
      deduplicationKey: incomingKey,
      pathNodes: Data([0x11]),
      pathLength: 1
    )
    var outgoing = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: channel.index,
      text: Self.meshSeqRingtone,
      timestamp: 1_700_000_050,
      direction: .outgoing,
      status: .sent,
      senderNodeName: "SelfNode"
    )
    outgoing.senderTimestamp = 0
    try await source.saveMessage(incoming)
    try await source.saveMessage(outgoing)

    let service = AppBackupService()
    let exported = try await service.export(persistenceStore: source)
    let envelope = try parseBackup(data: exported.data)

    let destination = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let result = try await service.importBackup(envelope: envelope, into: destination)
    #expect(result.messagesInserted == 2)

    let restored = try await destination.fetchMessages(radioID: radioID, channelIndex: channel.index)
    #expect(restored.count == 2)
    let restoredIncoming = try #require(restored.first { $0.id == incoming.id })
    #expect(restoredIncoming.text == Self.meshSeqRingtone)
    #expect(restoredIncoming.senderNodeName?.isEmpty == true)
    #expect(restoredIncoming.senderTimestamp == 0)
    #expect(restoredIncoming.isDatagramMeshSeq == true)
    #expect(restoredIncoming.deduplicationKey == incomingKey)

    let restoredOutgoing = try #require(restored.first { $0.id == outgoing.id })
    #expect(restoredOutgoing.text == Self.meshSeqRingtone)
    #expect(restoredOutgoing.senderNodeName == "SelfNode")
    #expect(restoredOutgoing.isDatagramMeshSeq == true)
  }

  @Test
  func `MeshSeq import collapses within 300s across same and relocated slots and keeps outside 300s`() async throws {
    let radioID = UUID()
    let secret = Data(repeating: 0x55, count: 16)
    let backupSlot: UInt8 = 2
    let localSlot: UInt8 = 5
    let field = try MeshSeqTransport.dataField(text: Self.meshSeqRingtone, senderName: "", sendTime: 0)
    let earlier: UInt32 = 1_700_000_000

    let destStore = try await PersistenceStore.createTestDataStore(radioID: radioID)
    try await destStore.saveChannel(ChannelDTO.testChannel(
      radioID: radioID, index: localSlot, name: "#music", secret: secret
    ))
    let local = makeMeshSeqIncoming(
      radioID: radioID,
      channelIndex: localSlot,
      senderName: "",
      deduplicationKey: DeduplicationKey.channelMeshSeq(channelIndex: localSlot, dataField: field),
      pathNodes: Data([0x11]),
      pathLength: 1,
      timestamp: earlier
    )
    try await destStore.saveMessage(local)

    let duplicateRelocated = makeMeshSeqIncoming(
      radioID: radioID,
      channelIndex: backupSlot,
      senderName: "",
      deduplicationKey: DeduplicationKey.channelMeshSeq(channelIndex: backupSlot, dataField: field),
      pathNodes: Data([0x22]),
      pathLength: 1,
      timestamp: earlier + 60
    )
    let later = earlier + ChannelAppDataEnvelope.datagramMatchWindowSeconds + 1
    let outsideWindow = makeMeshSeqIncoming(
      radioID: radioID,
      channelIndex: backupSlot,
      senderName: "",
      deduplicationKey: DeduplicationKey.channelMeshSeq(channelIndex: backupSlot, dataField: field),
      pathNodes: Data([0x33]),
      pathLength: 1,
      timestamp: later
    )

    let result = try await AppBackupService().importBackup(
      envelope: .test(
        devices: [DeviceDTO.testDevice(id: radioID, radioID: radioID)],
        channels: [ChannelDTO.testChannel(
          id: UUID(), radioID: radioID, index: backupSlot, name: "#music", secret: secret
        )],
        messages: [duplicateRelocated, outsideWindow]
      ),
      into: destStore
    )

    #expect(result.messagesInserted == 1)
    #expect(result.messagesSkipped == 1)
    let messages = try await destStore.fetchMessages(radioID: radioID, channelIndex: localSlot)
    #expect(messages.count == 2)
    let kept = try #require(messages.first { $0.id == local.id })
    #expect(kept.heardRepeats == 1)
    let repeats = try await destStore.fetchMessageRepeats(messageID: local.id)
    #expect(repeats.map(\.pathNodes) == [Data([0x22])])
  }

  @Test
  func `backup import keeps 0x0120 MCOimg and 0x0180 MeshSeq datagrams isolated by dataType`() async throws {
    let radioID = UUID()
    let secret = Data(repeating: 0x66, count: 16)
    let slot: UInt8 = 2
    let mcoPayload = try #require(Data(base64Encoded: "E3oBjQBCvgE="))
    let mcoText = try MCOImageCodec.text(fromAppPayload: mcoPayload)
    let mcoField = try MCOImageTransport.dataField(text: mcoText, senderName: "Ada")
    let seqField = try MeshSeqTransport.dataField(text: Self.meshSeqRingtone, senderName: "Ada", sendTime: 0)

    let destStore = try await PersistenceStore.createTestDataStore(radioID: radioID)
    try await destStore.saveChannel(ChannelDTO.testChannel(
      radioID: radioID, index: slot, name: "#north", secret: secret
    ))
    let mcoRow = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: slot,
      text: mcoText,
      timestamp: 1_700_000_000,
      direction: .incoming,
      pathLength: 1,
      senderNodeName: "Ada"
    )
    var localMCO = mcoRow
    localMCO.senderTimestamp = 0
    localMCO.deduplicationKey = DeduplicationKey.channelMCOImage(channelIndex: slot, dataField: mcoField)
    localMCO.pathNodes = Data([0x11])
    try await destStore.saveMessage(localMCO)

    let backupMeshSeq = makeMeshSeqIncoming(
      radioID: radioID,
      channelIndex: slot,
      senderName: "Ada",
      deduplicationKey: DeduplicationKey.channelMeshSeq(channelIndex: slot, dataField: seqField),
      pathNodes: Data([0x22]),
      pathLength: 1,
      timestamp: 1_700_000_005
    )

    let result = try await AppBackupService().importBackup(
      envelope: .test(
        devices: [DeviceDTO.testDevice(id: radioID, radioID: radioID)],
        channels: [ChannelDTO.testChannel(
          id: UUID(), radioID: radioID, index: slot, name: "#north", secret: secret
        )],
        messages: [backupMeshSeq]
      ),
      into: destStore
    )

    #expect(result.messagesInserted == 1)
    #expect(result.messagesSkipped == 0)
    let all = try await destStore.fetchMessages(radioID: radioID, channelIndex: slot)
    #expect(all.count == 2)
    #expect(all.contains { $0.isDatagramMCOImage })
    #expect(all.contains { $0.isDatagramMeshSeq })
  }

  @Test
  func `timed 0x0180 MeshSeq rows round-trip, deduplicate past 300s skew on same sendTime, and separate T vs T+1`() async throws {
    let radioID = UUID()
    let secret = Data(repeating: 0x77, count: 16)
    let slot: UInt8 = 3
    let t0: UInt32 = 1_700_000_000
    let fieldT0 = try MeshSeqTransport.dataField(text: Self.meshSeqRingtone, senderName: "Bea", sendTime: t0)
    let fieldT1 = try MeshSeqTransport.dataField(text: Self.meshSeqRingtone, senderName: "Bea", sendTime: t0 + 1)

    let destStore = try await PersistenceStore.createTestDataStore(radioID: radioID)
    try await destStore.saveChannel(ChannelDTO.testChannel(radioID: radioID, index: slot, name: "#timed", secret: secret))

    // Local timed outgoing (senderTimestamp: nil, non-zero timestamp) + timed incoming at t0.
    var outgoing = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: slot,
      text: Self.meshSeqRingtone,
      timestamp: t0 + 50,
      direction: .outgoing,
      status: .sent,
      senderNodeName: "SelfNode"
    )
    outgoing.senderTimestamp = nil
    try await destStore.saveMessage(outgoing)

    var localIncoming = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: slot,
      text: Self.meshSeqRingtone,
      timestamp: t0,
      direction: .incoming,
      pathLength: 1,
      senderNodeName: "Bea"
    )
    localIncoming.senderTimestamp = nil
    localIncoming.deduplicationKey = DeduplicationKey.channelMeshSeq(channelIndex: slot, dataField: fieldT0)
    localIncoming.pathNodes = Data([0x11])
    try await destStore.saveMessage(localIncoming)

    // Backup copy of identical sendTime t0 with >300s clock-corrected timestamp delta
    // plus a distinct sendTime t0 + 1 message within 300s.
    var skewedDuplicate = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: slot,
      text: Self.meshSeqRingtone,
      timestamp: t0 + 900,
      direction: .incoming,
      pathLength: 1,
      senderNodeName: "Bea"
    )
    skewedDuplicate.senderTimestamp = t0
    skewedDuplicate.deduplicationKey = DeduplicationKey.channelMeshSeq(channelIndex: slot, dataField: fieldT0)
    skewedDuplicate.pathNodes = Data([0x22])

    var nextSecondIncoming = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: slot,
      text: Self.meshSeqRingtone,
      timestamp: t0 + 1,
      direction: .incoming,
      pathLength: 1,
      senderNodeName: "Bea"
    )
    nextSecondIncoming.senderTimestamp = nil
    nextSecondIncoming.deduplicationKey = DeduplicationKey.channelMeshSeq(channelIndex: slot, dataField: fieldT1)

    let result = try await AppBackupService().importBackup(
      envelope: .test(
        devices: [DeviceDTO.testDevice(id: radioID, radioID: radioID)],
        channels: [ChannelDTO.testChannel(id: UUID(), radioID: radioID, index: slot, name: "#timed", secret: secret)],
        messages: [skewedDuplicate, nextSecondIncoming]
      ),
      into: destStore
    )

    #expect(result.messagesInserted == 1)
    #expect(result.messagesSkipped == 1)
    let all = try await destStore.fetchMessages(radioID: radioID, channelIndex: slot)
    #expect(all.count == 3)
    #expect(all.filter { $0.isDatagramMeshSeq && $0.hasWireSendTime }.count == 3)
    let repeats = try await destStore.fetchMessageRepeats(messageID: localIncoming.id)
    #expect(repeats.map(\.pathNodes) == [Data([0x22])])
  }
}
