import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("ChatTimeline search jump")
@MainActor
struct ChatTimelineSearchJumpTests {
  private func makeStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  private func makeContact(radioID: UUID, id: UUID = UUID()) -> ContactDTO {
    ContactDTO(
      id: id,
      radioID: radioID,
      publicKey: Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
      name: "TestContact",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  private func makeDirectMessage(
    id: UUID = UUID(),
    radioID: UUID,
    contactID: UUID,
    timestamp: UInt32,
    text: String
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: text,
      timestamp: timestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: .incoming,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: false,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  private func makeBoundTimeline(
    dataStore: PersistenceStore,
    conversationID: ChatConversationID
  ) -> ChatTimeline {
    let registry = ChatCoordinatorRegistry(dataStore: dataStore)
    let timeline = ChatTimeline(role: .interactive)
    timeline.bind(
      registry.coordinator(for: conversationID),
      dataStore: { dataStore },
      senderTables: { .empty },
      postApply: nil
    )
    return timeline
  }

  @Test
  func `cold open with includingSortDate widens initial window past pageSize`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contact = makeContact(radioID: radioID)
    try await store.saveContact(contact)

    var oldestTargetID = UUID()
    for index in 1...80 {
      let id = UUID()
      if index == 10 { oldestTargetID = id }
      try await store.saveMessage(makeDirectMessage(
        id: id,
        radioID: radioID,
        contactID: contact.id,
        timestamp: UInt32(index * 10),
        text: "Message \(index)"
      ))
    }

    let conversation = ChatConversationType.dm(contact)
    let timeline = makeBoundTimeline(dataStore: store, conversationID: conversation.coordinatorID)
    let targetDate = Date(timeIntervalSince1970: 100)

    let outcome = await timeline.open(
      conversation,
      reactions: nil,
      populateMode: .refreshWindow,
      includingSortDate: targetDate
    )

    guard case .loaded = outcome else {
      Issue.record("Expected loaded outcome")
      return
    }
    await timeline.coordinator?.buildItemsTask?.value
    #expect(timeline.itemIndexByID[oldestTargetID] != nil)
  }

  @Test
  func `ensureMessageLoadedForSearch loads older message and awaits baked items in one fetch`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contact = makeContact(radioID: radioID)
    try await store.saveContact(contact)

    var targetID = UUID()
    for index in 1...80 {
      let id = UUID()
      if index == 5 { targetID = id }
      try await store.saveMessage(makeDirectMessage(
        id: id,
        radioID: radioID,
        contactID: contact.id,
        timestamp: UInt32(index * 10),
        text: "Message \(index)"
      ))
    }

    let conversation = ChatConversationType.dm(contact)
    let timeline = makeBoundTimeline(dataStore: store, conversationID: conversation.coordinatorID)

    _ = await timeline.open(conversation, reactions: nil, populateMode: .replace)
    await timeline.coordinator?.buildItemsTask?.value
    #expect(timeline.itemIndexByID[targetID] == nil)

    let loaded = await timeline.ensureMessageLoadedForSearch(
      id: targetID,
      sortDate: Date(timeIntervalSince1970: 50),
      reactions: nil
    )

    #expect(loaded)
    #expect(timeline.itemIndexByID[targetID] != nil)
  }

  @Test
  func `ensureMessageLoadedForSearch returns false when message does not exist`() async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contact = makeContact(radioID: radioID)
    try await store.saveContact(contact)

    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: contact.id,
      timestamp: 100,
      text: "Present"
    ))

    let conversation = ChatConversationType.dm(contact)
    let timeline = makeBoundTimeline(dataStore: store, conversationID: conversation.coordinatorID)
    _ = await timeline.open(conversation, reactions: nil, populateMode: .replace)

    let loaded = await timeline.ensureMessageLoadedForSearch(
      id: UUID(),
      sortDate: Date(timeIntervalSince1970: 50),
      reactions: nil
    )

    #expect(!loaded)
  }
}
