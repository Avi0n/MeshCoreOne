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
  func `fetchMessageWindow honors olderContextCount and maxWindowLimit`() async throws {
    let store = try createTestStore()
    let radioID = UUID()
    let contactID = UUID()

    for index in 1...20 {
      try await store.saveMessage(MessageDTO.testDirectMessage(
        radioID: radioID,
        contactID: contactID,
        text: "Message \(index)",
        timestamp: UInt32(index * 10),
        createdAt: Date(timeIntervalSince1970: TimeInterval(index * 10))
      ))
    }

    let anchorDate = Date(timeIntervalSince1970: 150) // messages 15..20 = 6 rows
    let withContext = try await store.fetchMessageWindow(
      contactID: contactID,
      anchorSortDate: anchorDate,
      floorLimit: 4,
      olderContextCount: 3,
      maxWindowLimit: nil
    )
    #expect(withContext.messages.count == 9) // 6 + 3 older context rows
    #expect(withContext.hasMore == true)

    let capped = try await store.fetchMessageWindow(
      contactID: contactID,
      anchorSortDate: anchorDate,
      floorLimit: 4,
      olderContextCount: 10,
      maxWindowLimit: 8
    )
    #expect(capped.messages.count == 8)
    #expect(capped.hasMore == true)
  }
}
