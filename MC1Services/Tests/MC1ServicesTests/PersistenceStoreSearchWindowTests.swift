import Foundation
@testable import MC1Services
import Testing

@Suite("PersistenceStore centered window & cursor paging")
struct PersistenceStoreSearchWindowTests {
  private static let deepHistoryCount = 3000
  private static let halfWindow = 60

  private func makeStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  private func makeDM(
    id: UUID = UUID(),
    radioID: UUID,
    contactID: UUID,
    text: String,
    timestamp: UInt32,
    createdAt: Date? = nil,
    direction: MessageDirection = .incoming
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: text,
      timestamp: timestamp,
      createdAt: createdAt ?? Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: direction,
      status: .delivered,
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
      maxRetryAttempts: 0
    )
  }

  @Test
  func `deep 3000-message centered DM window returns bounded slice and exact flags`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contactID = UUID()

    var ids: [UUID] = []
    ids.reserveCapacity(Self.deepHistoryCount)
    for index in 1...Self.deepHistoryCount {
      let id = UUID()
      ids.append(id)
      try await store.saveMessage(makeDM(
        id: id,
        radioID: radioID,
        contactID: contactID,
        text: "msg-\(index)",
        timestamp: UInt32(index * 10)
      ))
    }

    let deepTargetID = ids[99]
    let deep = try #require(await store.fetchCenteredMessageWindow(
      messageID: deepTargetID,
      radioID: radioID,
      contactID: contactID,
      olderCount: Self.halfWindow,
      newerCount: Self.halfWindow
    ))

    #expect(deep.messages.count == (Self.halfWindow * 2) + 1)
    #expect(deep.messages.contains { $0.id == deepTargetID })
    #expect(deep.hasMoreOlder)
    #expect(deep.hasMoreNewer)
    #expect(deep.oldestCursor == deep.messages.first.map(MessagePageCursor.init(from:)))
    #expect(deep.newestCursor == deep.messages.last.map(MessagePageCursor.init(from:)))

    let nearTailID = ids[Self.deepHistoryCount - 20]
    let nearTail = try #require(await store.fetchCenteredMessageWindow(
      messageID: nearTailID,
      radioID: radioID,
      contactID: contactID,
      olderCount: Self.halfWindow,
      newerCount: Self.halfWindow
    ))
    #expect(nearTail.messages.contains { $0.id == nearTailID })
    #expect(nearTail.hasMoreOlder)
    #expect(!nearTail.hasMoreNewer)

    let nearHeadID = ids[10]
    let nearHead = try #require(await store.fetchCenteredMessageWindow(
      messageID: nearHeadID,
      radioID: radioID,
      contactID: contactID,
      olderCount: Self.halfWindow,
      newerCount: Self.halfWindow
    ))
    #expect(nearHead.messages.contains { $0.id == nearHeadID })
    #expect(!nearHead.hasMoreOlder)
    #expect(nearHead.hasMoreNewer)
  }

  @Test
  func `cursor walk across identical sortDate ties, cluster reorders, and hidden reactions has zero gaps or duplicates`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contactID = UUID()
    let tiedDate = Date(timeIntervalSince1970: 1000)

    var visibleIDs: [UUID] = []
    for index in 0..<5 {
      let id = UUID()
      visibleIDs.append(id)
      try await store.saveMessage(makeDM(
        id: id,
        radioID: radioID,
        contactID: contactID,
        text: "tie-\(index)",
        timestamp: 1000,
        createdAt: tiedDate
      ))
    }

    let burstBase: UInt32 = 2000
    let burstA = UUID()
    let burstB = UUID()
    let burstC = UUID()
    visibleIDs.append(contentsOf: [burstA, burstB, burstC])
    try await store.saveMessage(makeDM(
      id: burstA,
      radioID: radioID,
      contactID: contactID,
      text: "burst-a",
      timestamp: burstBase,
      createdAt: Date(timeIntervalSince1970: 2005)
    ))
    try await store.saveMessage(makeDM(
      id: burstB,
      radioID: radioID,
      contactID: contactID,
      text: "burst-b",
      timestamp: burstBase + 1,
      createdAt: Date(timeIntervalSince1970: 2001)
    ))
    try await store.saveMessage(makeDM(
      id: burstC,
      radioID: radioID,
      contactID: contactID,
      text: "burst-c",
      timestamp: burstBase + 1,
      createdAt: Date(timeIntervalSince1970: 2002)
    ))

    let hiddenReactionID = UUID()
    let hiddenTextA = ReactionParser.buildDMReactionText(emoji: "👍", targetText: "burst-a", targetTimestamp: burstBase)
    let hiddenTextB = ReactionParser.buildDMReactionText(emoji: "🔥", targetText: "burst-b", targetTimestamp: burstBase + 1)
    try await store.saveMessage(makeDM(
      id: hiddenReactionID,
      radioID: radioID,
      contactID: contactID,
      text: hiddenTextA,
      timestamp: 3000,
      direction: .outgoing
    ))
    try await store.saveMessage(makeDM(
      radioID: radioID,
      contactID: contactID,
      text: hiddenTextB,
      timestamp: 3001,
      direction: .outgoing
    ))

    let tailID = UUID()
    visibleIDs.append(tailID)
    try await store.saveMessage(makeDM(
      id: tailID,
      radioID: radioID,
      contactID: contactID,
      text: "tail",
      timestamp: 4000
    ))

    let hiddenWindow = try await store.fetchCenteredMessageWindow(
      messageID: hiddenReactionID,
      radioID: radioID,
      contactID: contactID,
      olderCount: 5,
      newerCount: 5
    )
    #expect(hiddenWindow == nil)

    let seedNew = try #require(await store.fetchCenteredMessageWindow(
      messageID: tailID,
      radioID: radioID,
      contactID: contactID,
      olderCount: 0,
      newerCount: 0
    ))
    var collectedOlder: [UUID] = seedNew.messages
      .filter { !$0.isHiddenOutgoingReaction(isDM: true) }
      .map(\.id)
    var olderCursor = seedNew.oldestCursor
    var hasMoreOlder = seedNew.hasMoreOlder
    while hasMoreOlder, let cursor = olderCursor {
      let page = try await store.fetchMessagesOlderThan(
        cursor: cursor,
        radioID: radioID,
        contactID: contactID,
        limit: 2
      )
      collectedOlder.append(contentsOf: page.messages
        .filter { !$0.isHiddenOutgoingReaction(isDM: true) }
        .map(\.id))
      olderCursor = page.boundaryCursor
      hasMoreOlder = page.hasMore
    }

    #expect(Set(collectedOlder) == Set(visibleIDs))
    #expect(collectedOlder.count == visibleIDs.count)

    let oldestTiedID = try #require(visibleIDs.prefix(5).min { $0.uuidString < $1.uuidString })
    let seedOld = try #require(await store.fetchCenteredMessageWindow(
      messageID: oldestTiedID,
      radioID: radioID,
      contactID: contactID,
      olderCount: 0,
      newerCount: 0
    ))
    var collectedNewer: [UUID] = seedOld.messages
      .filter { !$0.isHiddenOutgoingReaction(isDM: true) }
      .map(\.id)
    var newerCursor = seedOld.newestCursor
    var hasMoreNewer = seedOld.hasMoreNewer
    while hasMoreNewer, let cursor = newerCursor {
      let page = try await store.fetchMessagesNewerThan(
        cursor: cursor,
        radioID: radioID,
        contactID: contactID,
        limit: 2
      )
      collectedNewer.append(contentsOf: page.messages
        .filter { !$0.isHiddenOutgoingReaction(isDM: true) }
        .map(\.id))
      newerCursor = page.boundaryCursor
      hasMoreNewer = page.hasMore
    }

    #expect(Set(collectedNewer) == Set(visibleIDs))
    #expect(collectedNewer.count == visibleIDs.count)
  }

  @Test
  func `centered window and cursor paging isolate radioID, contactID, and channelIndex`() async throws {
    let store = try makeStore()
    let radioA = UUID()
    let radioB = UUID()
    let contactA = UUID()
    let contactB = UUID()

    let targetDM = UUID()
    try await store.saveMessage(makeDM(id: targetDM, radioID: radioA, contactID: contactA, text: "a", timestamp: 100))
    try await store.saveMessage(makeDM(radioID: radioB, contactID: contactA, text: "wrong-radio", timestamp: 105))
    try await store.saveMessage(makeDM(radioID: radioA, contactID: contactB, text: "wrong-contact", timestamp: 110))

    let dmWindow = try #require(await store.fetchCenteredMessageWindow(
      messageID: targetDM,
      radioID: radioA,
      contactID: contactA,
      olderCount: 5,
      newerCount: 5
    ))
    #expect(dmWindow.messages.map(\.id) == [targetDM])
    #expect(!dmWindow.hasMoreOlder)
    #expect(!dmWindow.hasMoreNewer)

    let wrongRadioWindow = try await store.fetchCenteredMessageWindow(
      messageID: targetDM,
      radioID: radioB,
      contactID: contactA,
      olderCount: 5,
      newerCount: 5
    )
    #expect(wrongRadioWindow == nil)

    let targetChannelMsg = UUID()
    let newerChannelMsg = UUID()
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: targetChannelMsg,
      radioID: radioA,
      channelIndex: 1,
      text: "ch1-old",
      timestamp: 100
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      id: newerChannelMsg,
      radioID: radioA,
      channelIndex: 1,
      text: "ch1-new",
      timestamp: 200
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioA,
      channelIndex: 2,
      text: "ch2-other",
      timestamp: 150
    ))
    try await store.saveMessage(MessageDTO.testChannelMessage(
      radioID: radioB,
      channelIndex: 1,
      text: "radioB-ch1",
      timestamp: 160
    ))

    let channelWindow = try #require(await store.fetchCenteredMessageWindow(
      messageID: targetChannelMsg,
      radioID: radioA,
      channelIndex: 1,
      olderCount: 5,
      newerCount: 0
    ))
    #expect(channelWindow.messages.map(\.id) == [targetChannelMsg])
    #expect(!channelWindow.hasMoreOlder)
    #expect(channelWindow.hasMoreNewer)

    let nextChannelPage = try await store.fetchMessagesNewerThan(
      cursor: #require(channelWindow.newestCursor),
      radioID: radioA,
      channelIndex: 1,
      limit: 5
    )
    #expect(nextChannelPage.messages.map(\.id) == [newerChannelMsg])
    #expect(!nextChannelPage.hasMore)
  }
}
