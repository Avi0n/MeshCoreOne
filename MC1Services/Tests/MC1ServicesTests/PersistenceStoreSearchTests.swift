import Foundation
@testable import MC1Services
import SwiftData
import Testing

@Suite("PersistenceStore search", .serialized)
struct PersistenceStoreSearchTests {
  private func createTestStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  @Test
  func `direct message search returns newest first and scopes by radioID and contactID`() async throws {
    let store = try createTestStore()
    let radioA = UUID()
    let radioB = UUID()
    let contact1 = UUID()
    let contact2 = UUID()

    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact1,
      text: "Bridge north is open",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact1,
      text: "Check bridge south",
      timestamp: 200,
      createdAt: Date(timeIntervalSince1970: 200)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact2,
      text: "Other contact bridge",
      timestamp: 300,
      createdAt: Date(timeIntervalSince1970: 300)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioB,
      contactID: contact1,
      text: "Other radio bridge",
      timestamp: 400,
      createdAt: Date(timeIntervalSince1970: 400)
    ))

    let hits = try await store.searchDirectMessages(
      radioID: radioA,
      contactID: contact1,
      query: ChatSearchQuery(rawQuery: "bridge"),
      limit: 50
    )

    #expect(hits.count == 2)
    #expect(hits[0].displayText == "Check bridge south")
    #expect(hits[1].displayText == "Bridge north is open")
  }

  @Test
  func `direct message search excludes hidden reactions and treats percent as a literal`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()

    let visibleID = UUID()
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: visibleID,
      radioID: radioID,
      contactID: contactID,
      text: "100% clear_path @Alice",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))

    var outgoingReaction = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "👍\n12345678",
      timestamp: 110,
      createdAt: Date(timeIntervalSince1970: 110),
      direction: .outgoing,
      status: .sent
    )
    outgoingReaction.reactionTargetMessageID = visibleID
    try await store.saveMessage(outgoingReaction)

    let incomingLegacyReaction = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "r:ab12:00",
      timestamp: 120,
      createdAt: Date(timeIntervalSince1970: 120),
      direction: .incoming,
      status: .delivered
    )
    try await store.saveMessage(incomingLegacyReaction)

    let percentHits = try await store.searchDirectMessages(
      radioID: radioID,
      contactID: contactID,
      query: ChatSearchQuery(rawQuery: "100%"),
      limit: 50
    )
    #expect(percentHits.map(\.id) == [visibleID])

    let reactionHits = try await store.searchDirectMessages(
      radioID: radioID,
      contactID: contactID,
      query: ChatSearchQuery(rawQuery: "ab12"),
      limit: 50
    )
    #expect(reactionHits.isEmpty)
  }

  @Test
  func `channel search matches text, senderNodeName with nil safety, MECP, and excludes blocked senders`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 1, name: "Ops")
    try await store.saveChannel(channel)

    try await store.saveBlockedChannelSender(BlockedChannelSenderDTO.testBlockedSender(name: "Spammer", radioID: radioID))

    let textHitID = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: textHitID,
      radioID: radioID,
      channelIndex: 1,
      text: "Supply drop ready",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100),
      direction: .incoming,
      senderNodeName: nil
    ))

    let senderHitID = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: senderHitID,
      radioID: radioID,
      channelIndex: 1,
      text: "On my way",
      timestamp: 200,
      createdAt: Date(timeIntervalSince1970: 200),
      direction: .incoming,
      senderNodeName: "Ranger"
    ))

    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: 1,
      text: "Supply from blocked",
      timestamp: 300,
      createdAt: Date(timeIntervalSince1970: 300),
      direction: .incoming,
      senderNodeName: "Spammer"
    ))

    let mecpID = UUID()
    let mecp = "MECP/0/M01"
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: mecpID,
      radioID: radioID,
      channelIndex: 1,
      text: mecp,
      timestamp: 400,
      createdAt: Date(timeIntervalSince1970: 400),
      direction: .incoming,
      senderNodeName: "Medic"
    ))

    let supplyHits = try await store.searchChannelMessages(
      radioID: radioID,
      channelIndex: 1,
      query: ChatSearchQuery(rawQuery: "supply"),
      limit: 50
    )
    #expect(supplyHits.map(\.id) == [textHitID])

    let senderHits = try await store.searchChannelMessages(
      radioID: radioID,
      channelIndex: 1,
      query: ChatSearchQuery(rawQuery: "Ranger"),
      limit: 50
    )
    #expect(senderHits.map(\.id) == [senderHitID])

    let mecpFirstWord = MECPCatalog.displayText(mecp).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "Medical"
    let mecpHits = try await store.searchChannelMessages(
      radioID: radioID,
      channelIndex: 1,
      query: ChatSearchQuery(rawQuery: mecpFirstWord),
      limit: 50
    )
    #expect(mecpHits.contains { $0.id == mecpID })
  }

  @Test
  func `room search enforces radioID and roomServer role and supports authorName nil hex fallback`() async throws {
    let store = try createTestStore()
    let radioA = UUID()
    let radioB = UUID()

    let roomA = RemoteNodeSessionDTO.testSession(radioID: radioA, name: "Ops Room", role: .roomServer)
    let repeaterA = RemoteNodeSessionDTO.testSession(radioID: radioA, name: "Hill Repeater", role: .repeater)
    try await store.saveRemoteNodeSessionDTO(roomA)
    try await store.saveRemoteNodeSessionDTO(repeaterA)

    let textHitID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      id: textHitID,
      sessionID: roomA.id,
      authorKeyPrefix: Data([0xDE, 0xAD, 0xBE, 0xEF]),
      authorName: nil,
      text: "Generator fueled",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))

    let authorHitID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      id: authorHitID,
      sessionID: roomA.id,
      authorKeyPrefix: Data([0x11, 0x22, 0x33, 0x44]),
      authorName: "Scout",
      text: "All clear",
      timestamp: 200,
      createdAt: Date(timeIntervalSince1970: 200)
    ))

    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      sessionID: repeaterA.id,
      text: "Generator repeater",
      timestamp: 300,
      createdAt: Date(timeIntervalSince1970: 300)
    ))

    let hitsA = try await store.searchRoomMessages(
      radioID: radioA,
      sessionID: roomA.id,
      query: ChatSearchQuery(rawQuery: "generator"),
      limit: 50
    )
    #expect(hitsA.map(\.id) == [textHitID])

    let hexHits = try await store.searchRoomMessages(
      radioID: radioA,
      sessionID: roomA.id,
      query: ChatSearchQuery(rawQuery: "DEADBEEF"),
      limit: 50
    )
    #expect(hexHits.map(\.id) == [textHitID])

    let authorHits = try await store.searchRoomMessages(
      radioID: radioA,
      sessionID: roomA.id,
      query: ChatSearchQuery(rawQuery: "Scout"),
      limit: 50
    )
    #expect(authorHits.map(\.id) == [authorHitID])

    let wrongRadioHits = try await store.searchRoomMessages(
      radioID: radioB,
      sessionID: roomA.id,
      query: ChatSearchQuery(rawQuery: "generator"),
      limit: 50
    )
    #expect(wrongRadioHits.isEmpty)

    let repeaterHits = try await store.searchRoomMessages(
      radioID: radioA,
      sessionID: repeaterA.id,
      query: ChatSearchQuery(rawQuery: "generator"),
      limit: 50
    )
    #expect(repeaterHits.isEmpty)
  }

  @Test
  func `global search spans DMs channels and rooms newest first and respects scope flags`() async throws {
    let store = try createTestStore()
    let radioA = UUID()
    let radioB = UUID()

    let alice = ContactDTO.testContact(
      radioID: radioA,
      publicKey: Data(repeating: 0x01, count: 32),
      name: "Alice",
      nickname: "Ali"
    )
    let radioBContact = ContactDTO.testContact(
      radioID: radioB,
      publicKey: Data(repeating: 0x02, count: 32),
      name: "Bob"
    )
    try await store.saveContact(alice)
    try await store.saveContact(radioBContact)

    let opsChannel = ChannelDTO.testChannel(
      radioID: radioA,
      index: 1,
      name: "Ops",
      secret: Data(repeating: 0x11, count: 16)
    )
    let radioBChannel = ChannelDTO.testChannel(
      radioID: radioB,
      index: 1,
      name: "OtherOps",
      secret: Data(repeating: 0x22, count: 16)
    )
    try await store.saveChannel(opsChannel)
    try await store.saveChannel(radioBChannel)

    let roomA = RemoteNodeSessionDTO.testSession(radioID: radioA, name: "Base Room", role: .roomServer)
    let roomB = RemoteNodeSessionDTO.testSession(radioID: radioB, name: "Other Room", role: .roomServer)
    try await store.saveRemoteNodeSessionDTO(roomA)
    try await store.saveRemoteNodeSessionDTO(roomB)

    let dmID = UUID()
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: dmID,
      radioID: radioA,
      contactID: alice.id,
      text: "Beacon check north",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))

    for index in 1...6 {
      try await store.saveMessage(MessageDTO.testChannelMessage(
        radioID: radioA,
        channelIndex: opsChannel.index,
        text: "Beacon relay \(index)",
        timestamp: UInt32(200 + index),
        createdAt: Date(timeIntervalSince1970: TimeInterval(200 + index)),
        direction: .incoming,
        senderNodeName: "Relay"
      ))
    }

    let roomHitID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      id: roomHitID,
      sessionID: roomA.id,
      authorKeyPrefix: Data([0xDE, 0xAD, 0xBE, 0xEF]),
      authorName: nil,
      text: "Beacon online",
      timestamp: 400,
      createdAt: Date(timeIntervalSince1970: 400)
    ))

    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioB,
      contactID: radioBContact.id,
      text: "Beacon radioB",
      timestamp: 500,
      createdAt: Date(timeIntervalSince1970: 500)
    ))
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      sessionID: roomB.id,
      text: "Beacon radioB room",
      timestamp: 600,
      createdAt: Date(timeIntervalSince1970: 600)
    ))

    let allHits = try await store.searchAllMessages(
      radioID: radioA,
      query: ChatSearchQuery(rawQuery: "beacon"),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 5
    )
    #expect(allHits.count == 5)
    #expect(allHits.first?.id == roomHitID)
    #expect(allHits.first?.conversationKind == .room)
    #expect(allHits.first?.conversationTitle == "Base Room")
    #expect(allHits.first?.senderName == "DEADBEEF")
    #expect(!allHits.contains { $0.id == dmID })

    let dmOnly = try await store.searchAllMessages(
      radioID: radioA,
      query: ChatSearchQuery(rawQuery: "beacon"),
      includeDirect: true,
      includeChannels: false,
      includeRooms: false,
      limit: 50
    )
    #expect(dmOnly.map(\.id) == [dmID])
    #expect(dmOnly.first?.conversationTitle == "Ali")
    #expect(dmOnly.first?.conversationKind == .direct)

    let channelOnly = try await store.searchAllMessages(
      radioID: radioA,
      query: ChatSearchQuery(rawQuery: "Relay"),
      includeDirect: false,
      includeChannels: true,
      includeRooms: false,
      limit: 50
    )
    #expect(channelOnly.count == 6)
    #expect(channelOnly.allSatisfy { $0.conversationKind == .channel && $0.channelIndex == opsChannel.index })

    let roomHexOnly = try await store.searchAllMessages(
      radioID: radioA,
      query: ChatSearchQuery(rawQuery: "DEADBEEF"),
      includeDirect: false,
      includeChannels: false,
      includeRooms: true,
      limit: 50
    )
    #expect(roomHexOnly.map(\.id) == [roomHitID])
  }

  @Test
  func `global search excludes blocked contacts repeaters sensors orphans inactive channels blocked senders and non-room sessions`() async throws {
    let store = try createTestStore()
    let radioID = UUID()

    let blockedContact = ContactDTO.testContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x03, count: 32),
      name: "BlockedUser",
      isBlocked: true
    )
    let repeaterContact = ContactDTO.testContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x04, count: 32),
      name: "HillRepeater",
      typeRawValue: ContactType.repeater.rawValue
    )
    let sensorContact = ContactDTO.testContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x05, count: 32),
      name: "WeatherSensor",
      typeRawValue: ContactType.sensor.rawValue
    )
    let visibleContact = ContactDTO.testContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x06, count: 32),
      name: "VisibleFriend"
    )
    try await store.saveContact(blockedContact)
    try await store.saveContact(repeaterContact)
    try await store.saveContact(sensorContact)
    try await store.saveContact(visibleContact)

    let emptyChannel = ChannelDTO.testChannel(
      radioID: radioID,
      index: 1,
      name: "",
      secret: Data(repeating: 0, count: 16)
    )
    let unnamedSecretChannel = ChannelDTO.testChannel(
      radioID: radioID,
      index: 2,
      name: "",
      secret: Data(repeating: 0x77, count: 16)
    )
    try await store.saveChannel(emptyChannel)
    try await store.saveChannel(unnamedSecretChannel)

    try await store.saveBlockedChannelSender(BlockedChannelSenderDTO.testBlockedSender(
      name: "ChannelSpam",
      radioID: radioID
    ))

    let repeaterSession = RemoteNodeSessionDTO.testSession(radioID: radioID, name: "RepSession", role: .repeater)
    try await store.saveRemoteNodeSessionDTO(repeaterSession)

    let visibleDMID = UUID()
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: visibleDMID,
      radioID: radioID,
      contactID: visibleContact.id,
      text: "Supply marker",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: blockedContact.id,
      text: "Supply blocked",
      timestamp: 110,
      createdAt: Date(timeIntervalSince1970: 110)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: repeaterContact.id,
      text: "Supply repeater",
      timestamp: 120,
      createdAt: Date(timeIntervalSince1970: 120)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: sensorContact.id,
      text: "Supply sensor",
      timestamp: 130,
      createdAt: Date(timeIntervalSince1970: 130)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "Supply orphan",
      timestamp: 140,
      createdAt: Date(timeIntervalSince1970: 140)
    ))

    let channelNilSenderID = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: channelNilSenderID,
      radioID: radioID,
      channelIndex: unnamedSecretChannel.index,
      text: "Supply cache",
      timestamp: 150,
      createdAt: Date(timeIntervalSince1970: 150),
      direction: .incoming,
      senderNodeName: nil
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: emptyChannel.index,
      text: "Supply inactive channel",
      timestamp: 160,
      createdAt: Date(timeIntervalSince1970: 160),
      direction: .incoming,
      senderNodeName: "Alice"
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: unnamedSecretChannel.index,
      text: "Supply spammer",
      timestamp: 170,
      createdAt: Date(timeIntervalSince1970: 170),
      direction: .incoming,
      senderNodeName: "ChannelSpam"
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: unnamedSecretChannel.index,
      text: "Supply blocked contact name",
      timestamp: 180,
      createdAt: Date(timeIntervalSince1970: 180),
      direction: .incoming,
      senderNodeName: "BlockedUser"
    ))
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      sessionID: repeaterSession.id,
      text: "Supply repeater room",
      timestamp: 210,
      createdAt: Date(timeIntervalSince1970: 210)
    ))

    let supplyHits = try await store.searchAllMessages(
      radioID: radioID,
      query: ChatSearchQuery(rawQuery: "Supply"),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 50
    )
    #expect(supplyHits.map(\.id) == [channelNilSenderID, visibleDMID])
    #expect(supplyHits.first?.channelIndex == unnamedSecretChannel.index)
  }

  @Test
  func `global search excludes reactions and MCOimg while matching MECP phrases`() async throws {
    let store = try createTestStore()
    let radioID = UUID()

    let visibleContact = ContactDTO.testContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x06, count: 32),
      name: "VisibleFriend"
    )
    try await store.saveContact(visibleContact)

    let channel = ChannelDTO.testChannel(
      radioID: radioID,
      index: 2,
      name: "Ops",
      secret: Data(repeating: 0x77, count: 16)
    )
    try await store.saveChannel(channel)

    let visibleDMID = UUID()
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: visibleDMID,
      radioID: radioID,
      contactID: visibleContact.id,
      text: "Base check",
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))

    var outgoingReaction = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: visibleContact.id,
      text: "👍\n12345678",
      timestamp: 190,
      createdAt: Date(timeIntervalSince1970: 190),
      direction: .outgoing,
      status: .sent
    )
    outgoingReaction.reactionTargetMessageID = visibleDMID
    try await store.saveMessage(outgoingReaction)

    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: visibleContact.id,
      text: "r:dead:00",
      timestamp: 200,
      createdAt: Date(timeIntervalSince1970: 200),
      direction: .incoming,
      status: .delivered
    ))

    let imageText = try MCOImageCodec.text(fromAppPayload: Data([0x13, 0x01, 0x02, 0x03, 0x04]))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: visibleContact.id,
      text: imageText,
      timestamp: 220,
      createdAt: Date(timeIntervalSince1970: 220)
    ))

    let mecp = "MECP/0/M01"
    let mecpID = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: mecpID,
      radioID: radioID,
      channelIndex: channel.index,
      text: mecp,
      timestamp: 230,
      createdAt: Date(timeIntervalSince1970: 230),
      direction: .incoming,
      senderNodeName: "Medic"
    ))

    let reactionHits = try await store.searchAllMessages(
      radioID: radioID,
      query: ChatSearchQuery(rawQuery: "dead"),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 50
    )
    #expect(reactionHits.isEmpty)

    let imageToken = String(imageText.dropFirst(4).prefix(2))
    let imageHits = try await store.searchAllMessages(
      radioID: radioID,
      query: ChatSearchQuery(rawQuery: imageToken),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 50
    )
    #expect(!imageHits.contains { $0.displayText == imageText })

    let mecpWord = MECPCatalog.displayText(mecp).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "Medical"
    let mecpHits = try await store.searchAllMessages(
      radioID: radioID,
      query: ChatSearchQuery(rawQuery: mecpWord),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 50
    )
    #expect(mecpHits.contains { $0.id == mecpID })
  }

  @Test
  func `DM, channel, room, and global search match mixed-prose sq1: on prose and exclude pure sq1: and song titles`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contact = ContactDTO.testContact(radioID: radioID, publicKey: Data(repeating: 0x05, count: 32), name: "Alice")
    try await store.saveContact(contact)
    let channel = ChannelDTO.testChannel(radioID: radioID, index: 1, name: "Ops", secret: Data(repeating: 0x15, count: 16))
    try await store.saveChannel(channel)
    let room = RemoteNodeSessionDTO.testSession(radioID: radioID, name: "Ops Room", role: .roomServer)
    try await store.saveRemoteNodeSessionDTO(room)

    let untitled = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let raw = try MeshSeqCodec.rawPayload(fromText: untitled)
    var titledPayload = Data(raw)
    titledPayload[2] |= 0x10
    let titleBytes = Array("Nokia Tune".utf8)
    titledPayload.append(7)
    titledPayload.append(UInt8(titleBytes.count))
    titledPayload.append(contentsOf: titleBytes)
    let titled = MeshSeqCodec.textPrefix + Base91.encode(titledPayload)
    let mixedText = "check \(titled)"

    let pureDMID = UUID()
    let mixedDMID = UUID()
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: pureDMID,
      radioID: radioID,
      contactID: contact.id,
      text: titled,
      timestamp: 100,
      createdAt: Date(timeIntervalSince1970: 100)
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      id: mixedDMID,
      radioID: radioID,
      contactID: contact.id,
      text: mixedText,
      timestamp: 110,
      createdAt: Date(timeIntervalSince1970: 110)
    ))

    let pureChannelID = UUID()
    let mixedChannelID = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: pureChannelID,
      radioID: radioID,
      channelIndex: channel.index,
      text: untitled,
      timestamp: 200,
      createdAt: Date(timeIntervalSince1970: 200),
      direction: .incoming,
      senderNodeName: "Ranger"
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: mixedChannelID,
      radioID: radioID,
      channelIndex: channel.index,
      text: mixedText,
      timestamp: 210,
      createdAt: Date(timeIntervalSince1970: 210),
      direction: .incoming,
      senderNodeName: "Ranger"
    ))

    let pureRoomID = UUID()
    let mixedRoomID = UUID()
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      id: pureRoomID,
      sessionID: room.id,
      authorName: "Scout",
      text: titled,
      timestamp: 300,
      createdAt: Date(timeIntervalSince1970: 300)
    ))
    try await store.saveRoomMessage(RoomMessageDTO.testRoomMessage(
      id: mixedRoomID,
      sessionID: room.id,
      authorName: "Scout",
      text: mixedText,
      timestamp: 310,
      createdAt: Date(timeIntervalSince1970: 310)
    ))

    let dmHits = try await store.searchDirectMessages(
      radioID: radioID,
      contactID: contact.id,
      query: ChatSearchQuery(rawQuery: "check"),
      limit: 50
    )
    #expect(dmHits.map(\.id) == [mixedDMID])
    #expect(dmHits.first?.displayText == "check ♪ Nokia Tune")

    let channelProseHits = try await store.searchChannelMessages(
      radioID: radioID,
      channelIndex: channel.index,
      query: ChatSearchQuery(rawQuery: "check"),
      limit: 50
    )
    #expect(channelProseHits.map(\.id) == [mixedChannelID])

    let channelSenderHits = try await store.searchChannelMessages(
      radioID: radioID,
      channelIndex: channel.index,
      query: ChatSearchQuery(rawQuery: "Ranger"),
      limit: 50
    )
    #expect(channelSenderHits.map(\.id) == [mixedChannelID])

    let roomHits = try await store.searchRoomMessages(
      radioID: radioID,
      sessionID: room.id,
      query: ChatSearchQuery(rawQuery: "check"),
      limit: 50
    )
    #expect(roomHits.map(\.id) == [mixedRoomID])
    #expect(roomHits.first?.displayText == "check ♪ Nokia Tune")

    let globalHits = try await store.searchAllMessages(
      radioID: radioID,
      query: ChatSearchQuery(rawQuery: "check"),
      includeDirect: true,
      includeChannels: true,
      includeRooms: true,
      limit: 50
    )
    #expect(Set(globalHits.map(\.id)) == [mixedDMID, mixedChannelID, mixedRoomID])

    for blockedQuery in ["fKAyc7", "Nokia"] {
      let query = ChatSearchQuery(rawQuery: blockedQuery)
      #expect(try await store.searchDirectMessages(radioID: radioID, contactID: contact.id, query: query, limit: 50).isEmpty)
      #expect(try await store.searchChannelMessages(radioID: radioID, channelIndex: channel.index, query: query, limit: 50).isEmpty)
      #expect(try await store.searchRoomMessages(radioID: radioID, sessionID: room.id, query: query, limit: 50).isEmpty)
      #expect(try await store.searchAllMessages(
        radioID: radioID,
        query: query,
        includeDirect: true,
        includeChannels: true,
        includeRooms: true,
        limit: 50
      ).isEmpty)
    }
  }
}
