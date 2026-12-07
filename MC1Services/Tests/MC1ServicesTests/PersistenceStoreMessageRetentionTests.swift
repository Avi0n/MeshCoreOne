import Foundation
@testable import MC1Services
import MeshCore
import os
import Testing

@Suite("PersistenceStore message retention")
struct PersistenceStoreMessageRetentionTests {
  private enum FaultError: Error {
    case injected
  }

  private func makeStore() async throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  @Test
  func `countMessagesOlderThan uses createdAt not wire timestamp and excludes hidden reactions`() async throws {
    let store = try await makeStore()
    let radioID = UUID()
    let contactID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)

    let expiredDM = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "expired dm",
      timestamp: 1_749_000_000,
      createdAt: cutoff.addingTimeInterval(-60)
    )
    try await store.saveMessage(expiredDM)

    let skewedNewDM = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "new skewed",
      timestamp: 1,
      createdAt: cutoff.addingTimeInterval(60)
    )
    try await store.saveMessage(skewedNewDM)

    let reactionWire = MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: "+r:abc:👍",
      timestamp: 100,
      createdAt: cutoff.addingTimeInterval(-120),
      direction: .outgoing,
      status: .sent,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      reactionTargetMessageID: expiredDM.id
    )
    try await store.saveMessage(reactionWire)

    let sessionID = UUID()
    let expiredRoom = RoomMessageDTO.testRoomMessage(
      sessionID: sessionID,
      text: "old room",
      timestamp: 1_749_000_000,
      createdAt: cutoff.addingTimeInterval(-30)
    )
    let skewedFreshRoom = RoomMessageDTO.testRoomMessage(
      sessionID: sessionID,
      text: "fresh skewed room",
      timestamp: 1,
      createdAt: cutoff.addingTimeInterval(60)
    )
    try await store.saveRoomMessage(expiredRoom)
    try await store.saveRoomMessage(skewedFreshRoom)

    let count = try await store.countMessagesOlderThan(cutoff)
    #expect(count == 2)
  }

  @Test
  func `pruneMessagesOlderThan preserves DM unreads, Unread reminders, and Clear semantics across radios`() async throws {
    let store = try await makeStore()
    let radioA = UUID()
    let radioB = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)

    let contact1 = ContactDTO.testContact(
      radioID: radioA,
      publicKey: Data(repeating: 0x11, count: 32),
      name: "Alice",
      lastMessageDate: now,
      unreadCount: 2,
      unreadMentionCount: 1
    )
    try await store.saveContact(contact1)

    for index in 0..<3 {
      try await store.saveMessage(MessageDTO.testDirectMessage(
        radioID: radioA,
        contactID: contact1.id,
        text: "old read \(index)",
        createdAt: cutoff.addingTimeInterval(-Double(index + 1) * 60),
        direction: .incoming,
        isRead: false,
        containsSelfMention: true
      ))
    }
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact1.id,
      text: "fresh unread 1",
      createdAt: cutoff.addingTimeInterval(60),
      direction: .incoming,
      isRead: false,
      containsSelfMention: true
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact1.id,
      text: "fresh unread 2",
      createdAt: cutoff.addingTimeInterval(120),
      direction: .incoming,
      isRead: false
    ))

    let contact2 = ContactDTO.testContact(
      radioID: radioB,
      publicKey: Data(repeating: 0x22, count: 32),
      name: "Bob",
      lastMessageDate: now,
      unreadCount: 1
    )
    try await store.saveContact(contact2)
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioB,
      contactID: contact2.id,
      text: "old incoming",
      createdAt: cutoff.addingTimeInterval(-60),
      direction: .incoming,
      isRead: false
    ))
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioB,
      contactID: contact2.id,
      text: "new outgoing",
      createdAt: cutoff.addingTimeInterval(60),
      direction: .outgoing,
      isRead: true
    ))

    let contact3Date = cutoff.addingTimeInterval(-120)
    let contact3 = ContactDTO.testContact(
      radioID: radioA,
      publicKey: Data(repeating: 0x33, count: 32),
      name: "Carol",
      lastMessageDate: contact3Date,
      unreadCount: 4,
      unreadMentionCount: 2
    )
    try await store.saveContact(contact3)
    try await store.saveMessage(MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: contact3.id,
      text: "only old",
      createdAt: contact3Date,
      direction: .incoming,
      isRead: false,
      containsSelfMention: true
    ))

    let result = try await store.pruneMessagesOlderThan(cutoff)
    #expect(result.deletedMessages == 5)
    #expect(result.affectedConversationIDs == [
      .dm(radioID: radioA, contactID: contact1.id),
      .dm(radioID: radioB, contactID: contact2.id),
      .dm(radioID: radioA, contactID: contact3.id),
    ])

    let c1After = try #require(await store.fetchContact(id: contact1.id))
    #expect(c1After.unreadCount == 2)
    #expect(c1After.unreadMentionCount == 1)

    let c2After = try #require(await store.fetchContact(id: contact2.id))
    #expect(c2After.unreadCount == 1)

    let c3After = try #require(await store.fetchContact(id: contact3.id))
    #expect(c3After.unreadCount == 0)
    #expect(c3After.unreadMentionCount == 0)
    #expect(c3After.lastMessageDate == contact3Date)
  }

  @Test
  func `pruneMessagesOlderThan cascades outgoing reactions and child rows while preserving room sync cursor`() async throws {
    let store = try await makeStore()
    let radioA = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)

    let channel = ChannelDTO.testChannel(
      radioID: radioA,
      index: 1,
      name: "Ops",
      lastMessageDate: cutoff.addingTimeInterval(-60),
      unreadCount: 3,
      unreadMentionCount: 1
    )
    try await store.saveChannel(channel)
    let expiredChannelMsg = MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 1,
      text: "old channel msg",
      createdAt: cutoff.addingTimeInterval(-60),
      direction: .incoming,
      isRead: false,
      containsSelfMention: true
    )
    try await store.saveMessage(expiredChannelMsg)
    let newerReactionMsg = MessageDTO(
      id: UUID(),
      radioID: radioA,
      contactID: nil,
      channelIndex: 1,
      text: "+c:abcd:👍",
      timestamp: UInt32(now.timeIntervalSince1970),
      createdAt: cutoff.addingTimeInterval(30),
      direction: .outgoing,
      status: .pending,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      reactionTargetMessageID: expiredChannelMsg.id
    )
    try await store.saveMessage(newerReactionMsg)
    try await store.upsertPendingSend(PendingSendDTO(
      id: UUID(),
      radioID: radioA,
      messageID: newerReactionMsg.id,
      kind: .channel,
      contactID: nil,
      channelIndex: 1,
      isResend: false,
      messageText: newerReactionMsg.text,
      messageTimestamp: newerReactionMsg.timestamp,
      localNodeName: "Me",
      sequence: 1,
      enqueuedAt: newerReactionMsg.createdAt
    ))
    try await store.saveReaction(ReactionDTO.testReaction(
      messageID: expiredChannelMsg.id,
      radioID: radioA,
      channelIndex: 1
    ))
    try await store.saveMessageRepeat(MessageRepeatDTO.testRepeat(messageID: expiredChannelMsg.id))

    let roomSyncTimestamp = UInt32(cutoff.addingTimeInterval(-30).timeIntervalSince1970)
    let roomDate = Date(timeIntervalSince1970: TimeInterval(roomSyncTimestamp))
    let room = RemoteNodeSessionDTO.testSession(
      radioID: radioA,
      name: "Room1",
      unreadCount: 5,
      lastSyncTimestamp: roomSyncTimestamp,
      lastMessageDate: roomDate
    )
    try await store.saveRemoteNodeSessionDTO(room)
    let roomMsg = RoomMessageDTO.testRoomMessage(
      sessionID: room.id,
      text: "old room post",
      timestamp: roomSyncTimestamp,
      createdAt: roomDate
    )
    try await store.saveRoomMessage(roomMsg)

    let result = try await store.pruneMessagesOlderThan(cutoff)
    #expect(result.deletedMessages == 1)
    #expect(result.deletedRoomMessages == 1)
    #expect(result.deletedMessageIDs.contains(expiredChannelMsg.id))
    #expect(result.deletedMessageIDs.contains(newerReactionMsg.id))
    #expect(result.deletedMessageIDs.contains(roomMsg.id))
    #expect(result.affectedConversationIDs == [.channel(radioID: radioA, channelIndex: 1)])
    #expect(result.affectedRoomSessionIDs == [room.id])

    let chAfter = try #require(await store.fetchChannel(radioID: radioA, index: 1))
    #expect(chAfter.unreadCount == 0)
    #expect(chAfter.unreadMentionCount == 0)
    #expect(chAfter.lastMessageDate == nil)

    #expect(try await store.fetchMessage(id: newerReactionMsg.id) == nil)
    #expect(try await store.fetchPendingSends(radioID: radioA).isEmpty)
    #expect(try await store.fetchAllReactions(radioID: radioA).isEmpty)
    #expect(try await store.fetchMessageRepeats(messageID: expiredChannelMsg.id).isEmpty)

    let roomAfter = try #require(await store.fetchRemoteNodeSession(id: room.id))
    #expect(roomAfter.unreadCount == 0)
    #expect(roomAfter.lastMessageDate == roomDate)
    #expect(roomAfter.lastSyncTimestamp == roomSyncTimestamp)
  }

  @Test
  func `pruneMessagesOlderThan handles multi-batch deletion above 500 rows and rolls back cleanly on fault`() async throws {
    let store = try await makeStore()
    let radioID = UUID()
    let contactID = UUID()
    let cutoff = Date(timeIntervalSince1970: 1_750_000_000)

    let contact = ContactDTO.testContact(
      id: contactID,
      radioID: radioID,
      publicKey: Data(repeating: 0x55, count: 32),
      lastMessageDate: cutoff,
      unreadCount: 1
    )
    try await store.saveContact(contact)

    for index in 0..<550 {
      try await store.saveMessage(MessageDTO.testDirectMessage(
        radioID: radioID,
        contactID: contactID,
        text: "batch msg \(index)",
        createdAt: cutoff.addingTimeInterval(-Double(index + 1)),
        direction: .incoming
      ))
    }
    let survivingMsg = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "surviving",
      createdAt: cutoff.addingTimeInterval(60),
      direction: .incoming
    )
    try await store.saveMessage(survivingMsg)

    let batchAttempts = OSAllocatedUnfairLock(initialState: 0)
    await store.setPruneMessagesFaultInjection {
      let attempt = batchAttempts.withLock { value in
        value += 1
        return value
      }
      if attempt == 2 {
        throw FaultError.injected
      }
    }

    let committedBeforeFault = OSAllocatedUnfairLock(initialState: MessageRetentionPruneResult.empty)
    await #expect(throws: FaultError.self) {
      try await store.pruneMessagesOlderThan(cutoff, batchSize: 300) { batch in
        committedBeforeFault.withLock { $0.formMerge(batch) }
      }
    }

    let partial = committedBeforeFault.withLock { $0 }
    #expect(partial.deletedMessages == 300)
    #expect(partial.affectedConversationIDs == [.dm(radioID: radioID, contactID: contactID)])
    let remainingAfterFault = try await store.fetchAllMessages(radioID: radioID)
    #expect(remainingAfterFault.count == 251)

    await store.setPruneMessagesFaultInjection(nil)
    let finalResult = try await store.pruneMessagesOlderThan(cutoff, batchSize: 300)
    #expect(finalResult.deletedMessages == 250)

    let remainingFinal = try await store.fetchAllMessages(radioID: radioID)
    #expect(remainingFinal.map(\.id) == [survivingMsg.id])
    let contactAfter = try #require(await store.fetchContact(id: contactID))
    #expect(contactAfter.unreadCount == 1)
  }

  @Test
  func `pruneMessagesOlderThan clamps DM and room counters downward and keeps exact cutoff boundary`() async throws {
    let store = try await makeStore()
    let radioA = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)
    let freshDate = cutoff.addingTimeInterval(120)
    let oldDate = cutoff.addingTimeInterval(-120)

    let dmContact = ContactDTO.testContact(
      radioID: radioA,
      publicKey: Data(repeating: 0x61, count: 32),
      name: "ClampDM",
      lastMessageDate: freshDate,
      unreadCount: 5,
      unreadMentionCount: 4
    )
    try await store.saveContact(dmContact)
    for idx in 0..<2 {
      try await store.saveMessage(MessageDTO.testDirectMessage(
        radioID: radioA,
        contactID: dmContact.id,
        text: "old dm \(idx)",
        createdAt: oldDate.addingTimeInterval(-Double(idx)),
        direction: .incoming,
        containsSelfMention: true
      ))
    }
    let boundaryDM = MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: dmContact.id,
      text: "exact cutoff",
      createdAt: cutoff,
      direction: .incoming
    )
    let freshDM = MessageDTO.testDirectMessage(
      radioID: radioA,
      contactID: dmContact.id,
      text: "fresh mention",
      createdAt: freshDate,
      direction: .incoming,
      containsSelfMention: true
    )
    try await store.saveMessage(boundaryDM)
    try await store.saveMessage(freshDM)

    let room = RemoteNodeSessionDTO.testSession(
      radioID: radioA,
      name: "PartialRoom",
      unreadCount: 5,
      lastSyncTimestamp: UInt32(oldDate.timeIntervalSince1970),
      lastMessageDate: freshDate
    )
    try await store.saveRemoteNodeSessionDTO(room)
    let expiredRoomMsg = RoomMessageDTO.testRoomMessage(
      sessionID: room.id,
      text: "old room",
      timestamp: UInt32(oldDate.timeIntervalSince1970),
      createdAt: oldDate
    )
    let survivingRoomMsg = RoomMessageDTO.testRoomMessage(
      sessionID: room.id,
      text: "fresh skewed room",
      timestamp: 1,
      createdAt: freshDate
    )
    try await store.saveRoomMessage(expiredRoomMsg)
    try await store.saveRoomMessage(survivingRoomMsg)

    let result = try await store.pruneMessagesOlderThan(cutoff)
    #expect(result.deletedMessages == 2)
    #expect(result.deletedRoomMessages == 1)

    let dmAfter = try #require(await store.fetchContact(id: dmContact.id))
    #expect(dmAfter.unreadCount == 2)
    #expect(dmAfter.unreadMentionCount == 1)
    let survivingDMs = try await store.fetchMessages(contactID: dmContact.id, limit: 10, offset: 0)
    #expect(Set(survivingDMs.map(\.id)) == [boundaryDM.id, freshDM.id])

    let roomAfter = try #require(await store.fetchRemoteNodeSession(id: room.id))
    #expect(roomAfter.unreadCount == 1)
    let remainingRoomMsgs = try await store.fetchRoomMessages(sessionID: room.id, limit: nil, offset: nil)
    #expect(remainingRoomMsgs.map(\.id) == [survivingRoomMsg.id])
  }

  @Test
  func `pruneMessagesOlderThan isolates cross-radio channels, handles zero-unread channels, and preserves surviving child rows`() async throws {
    let store = try await makeStore()
    let radioA = UUID()
    let radioB = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)
    let freshDate = cutoff.addingTimeInterval(120)
    let oldDate = cutoff.addingTimeInterval(-120)

    let chA1 = ChannelDTO.testChannel(
      radioID: radioA,
      index: 1,
      name: "GeneralA",
      lastMessageDate: freshDate,
      unreadCount: 5,
      unreadMentionCount: 3
    )
    let chB1 = ChannelDTO.testChannel(
      radioID: radioB,
      index: 1,
      name: "GeneralB",
      lastMessageDate: freshDate,
      unreadCount: 4,
      unreadMentionCount: 2
    )
    let chA2ReadSurviving = ChannelDTO.testChannel(
      radioID: radioA,
      index: 2,
      name: "ReadSurviving",
      lastMessageDate: freshDate,
      unreadCount: 0,
      unreadMentionCount: 0
    )
    let chA3ReadEmptied = ChannelDTO.testChannel(
      radioID: radioA,
      index: 3,
      name: "ReadEmptied",
      lastMessageDate: oldDate,
      unreadCount: 0,
      unreadMentionCount: 0
    )
    try await store.saveChannel(chA1)
    try await store.saveChannel(chB1)
    try await store.saveChannel(chA2ReadSurviving)
    try await store.saveChannel(chA3ReadEmptied)

    let expiredChMsg = MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 1,
      text: "old ch",
      createdAt: oldDate,
      direction: .incoming,
      containsSelfMention: true
    )
    let survivingChMsg = MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 1,
      text: "fresh ch",
      createdAt: freshDate,
      direction: .incoming,
      containsSelfMention: true
    )
    let survivingReactionWire = MessageDTO(
      id: UUID(),
      radioID: radioA,
      contactID: nil,
      channelIndex: 1,
      text: "+c:ok:👍",
      timestamp: UInt32(freshDate.timeIntervalSince1970),
      createdAt: freshDate,
      direction: .outgoing,
      status: .pending,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      reactionTargetMessageID: survivingChMsg.id
    )
    try await store.saveMessage(expiredChMsg)
    try await store.saveMessage(survivingChMsg)
    try await store.saveMessage(survivingReactionWire)
    try await store.upsertPendingSend(PendingSendDTO(
      id: UUID(),
      radioID: radioA,
      messageID: survivingReactionWire.id,
      kind: .channel,
      contactID: nil,
      channelIndex: 1,
      isResend: false,
      messageText: survivingReactionWire.text,
      messageTimestamp: survivingReactionWire.timestamp,
      localNodeName: "Me",
      sequence: 1,
      enqueuedAt: freshDate
    ))
    try await store.saveReaction(ReactionDTO.testReaction(
      messageID: survivingChMsg.id,
      radioID: radioA,
      channelIndex: 1
    ))
    try await store.saveMessageRepeat(MessageRepeatDTO.testRepeat(messageID: survivingChMsg.id))

    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioB,
      channelIndex: 1,
      text: "radioB fresh",
      createdAt: freshDate,
      direction: .incoming
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 2,
      text: "ch2 old",
      createdAt: oldDate,
      direction: .incoming
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 2,
      text: "ch2 fresh",
      createdAt: freshDate,
      direction: .incoming
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 3,
      text: "ch3 old only",
      createdAt: oldDate,
      direction: .incoming
    ))

    let result = try await store.pruneMessagesOlderThan(cutoff)
    #expect(result.deletedMessages == 3)
    #expect(result.deletedRoomMessages == 0)

    let chA1After = try #require(await store.fetchChannel(radioID: radioA, index: 1))
    #expect(chA1After.unreadCount == 1)
    #expect(chA1After.unreadMentionCount == 1)
    #expect(chA1After.lastMessageDate == freshDate)
    #expect(try await store.fetchMessage(id: survivingReactionWire.id) != nil)
    #expect(try await store.fetchPendingSends(radioID: radioA).map(\.messageID) == [survivingReactionWire.id])
    #expect(try await store.fetchAllReactions(radioID: radioA).map(\.messageID) == [survivingChMsg.id])
    #expect(try await store.fetchMessageRepeats(messageID: survivingChMsg.id).count == 1)

    let chB1After = try #require(await store.fetchChannel(radioID: radioB, index: 1))
    #expect(chB1After.unreadCount == 4)
    #expect(chB1After.unreadMentionCount == 2)
    #expect(chB1After.lastMessageDate == freshDate)

    let chA2After = try #require(await store.fetchChannel(radioID: radioA, index: 2))
    #expect(chA2After.lastMessageDate == freshDate)
    let chA3After = try #require(await store.fetchChannel(radioID: radioA, index: 3))
    #expect(chA3After.lastMessageDate == nil)
  }

  @Test
  func `pruneMessagesOlderThan fault rollback preserves child cascades, counters, lastMessageDate, room messages, and deferred RXLog writes`() async throws {
    let store = try await makeStore()
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86400)
    let oldDate = cutoff.addingTimeInterval(-60)

    let contactID = UUID()
    try await store.saveContact(ContactDTO.testContact(
      id: contactID,
      radioID: radioID,
      publicKey: Data(repeating: 0x77, count: 32),
      lastMessageDate: oldDate,
      unreadCount: 2,
      unreadMentionCount: 1
    ))
    let expiredDM = MessageDTO.testDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "old dm",
      createdAt: oldDate,
      direction: .incoming,
      isRead: false,
      containsSelfMention: true
    )
    try await store.saveMessage(expiredDM)
    let reactionWire = MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: "+r:abcd:👍",
      timestamp: UInt32(now.timeIntervalSince1970),
      createdAt: now,
      direction: .outgoing,
      status: .pending,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      reactionTargetMessageID: expiredDM.id
    )
    try await store.saveMessage(reactionWire)
    try await store.upsertPendingSend(PendingSendDTO(
      id: UUID(),
      radioID: radioID,
      messageID: reactionWire.id,
      kind: .dm,
      contactID: contactID,
      channelIndex: nil,
      isResend: false,
      messageText: reactionWire.text,
      messageTimestamp: reactionWire.timestamp,
      localNodeName: "Me",
      sequence: 1,
      enqueuedAt: now
    ))
    try await store.saveReaction(ReactionDTO.testReaction(
      messageID: expiredDM.id,
      radioID: radioID,
      contactID: contactID
    ))
    try await store.saveMessageRepeat(MessageRepeatDTO.testRepeat(messageID: expiredDM.id))

    try await store.saveChannel(ChannelDTO.testChannel(
      radioID: radioID,
      index: 1,
      name: "Ops",
      lastMessageDate: oldDate,
      unreadCount: 2,
      unreadMentionCount: 1
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: 1,
      text: "old channel",
      createdAt: oldDate,
      direction: .incoming,
      isRead: false,
      containsSelfMention: true
    ))

    let room = RemoteNodeSessionDTO.testSession(
      radioID: radioID,
      name: "Room",
      unreadCount: 3,
      lastSyncTimestamp: UInt32(oldDate.timeIntervalSince1970),
      lastMessageDate: oldDate
    )
    try await store.saveRemoteNodeSessionDTO(room)
    let roomMsg = RoomMessageDTO.testRoomMessage(
      sessionID: room.id,
      text: "old room",
      timestamp: UInt32(oldDate.timeIntervalSince1970),
      createdAt: oldDate
    )
    try await store.saveRoomMessage(roomMsg)

    let parsed = ParsedRxLogData(
      snr: 9.0,
      rssi: -70,
      rawPayload: Data([0x15, 0x01, 0x02, 0x03]),
      routeType: .flood,
      payloadType: .groupText,
      payloadVersion: 0,
      payloadTypeBits: 5,
      transportCode: nil,
      pathLength: 1,
      pathNodes: [0x42],
      packetPayload: Data([0xAB, 0xCD, 0xEF])
    )
    let deferredRxLog = RxLogEntryDTO(
      radioID: radioID,
      receivedAt: now,
      from: parsed,
      channelIndex: 1,
      channelName: "Ops",
      decryptStatus: .success,
      senderTimestamp: UInt32(now.timeIntervalSince1970),
      regionScope: nil,
      regionScopeMatches: [],
      decodedText: "Buffered packet"
    )
    try await store.saveRxLogEntry(deferredRxLog)

    await store.setPruneMessagesFaultInjection { throw FaultError.injected }
    await #expect(throws: FaultError.self) {
      _ = try await store.pruneMessagesOlderThan(cutoff)
    }
    await store.setPruneMessagesFaultInjection(nil)

    #expect(try await store.fetchAllMessages(radioID: radioID).count == 3)
    #expect(try await store.fetchMessage(id: reactionWire.id) != nil)
    #expect(try await store.fetchPendingSends(radioID: radioID).map(\.messageID) == [reactionWire.id])
    #expect(try await store.fetchAllReactions(radioID: radioID).map(\.messageID) == [expiredDM.id])
    #expect(try await store.fetchMessageRepeats(messageID: expiredDM.id).count == 1)
    #expect(try await store.fetchRoomMessages(sessionID: room.id, limit: nil, offset: nil).map(\.id) == [roomMsg.id])
    #expect(try await store.fetchRxLogEntries(radioID: radioID).map(\.id) == [deferredRxLog.id])

    let contactAfter = try #require(await store.fetchContact(id: contactID))
    #expect(contactAfter.unreadCount == 2)
    #expect(contactAfter.unreadMentionCount == 1)

    let channelAfter = try #require(await store.fetchChannel(radioID: radioID, index: 1))
    #expect(channelAfter.unreadCount == 2)
    #expect(channelAfter.unreadMentionCount == 1)
    #expect(channelAfter.lastMessageDate == oldDate)

    let roomAfter = try #require(await store.fetchRemoteNodeSession(id: room.id))
    #expect(roomAfter.unreadCount == 3)
  }
}
