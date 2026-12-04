import Foundation
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("ChatSendQueue stopped session", .timeLimit(.minutes(1)))
@MainActor
struct ChatSendQueueStoppedSessionTests {
  @Test
  func `channel drain halts without spinning when session is not running`() async throws {
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let radioID = UUID()
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID))
    try await store.saveChannel(.testChannel(radioID: radioID, index: 0))

    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let messageService = MessageService(session: session, dataStore: store, contactService: nil)
    let channelService = ChannelService(session: session, dataStore: store, rxLogService: nil)
    let queue = ChatSendQueueService(
      radioID: radioID,
      dataStore: store,
      messageService: messageService,
      channelService: channelService,
      reactionService: ReactionService()
    )

    let pending = try await messageService.createPendingChannelMessage(
      text: "Stopped session channel send",
      channelIndex: 0,
      radioID: radioID
    )
    let envelope = ChannelMessageEnvelope(
      messageID: pending.id,
      channelIndex: 0,
      isResend: false,
      messageText: pending.text,
      messageTimestamp: pending.timestamp,
      localNodeName: "Local"
    )
    _ = try await store.insertPendingSendAssigningSequence(PendingSendDTO(envelope: envelope, radioID: radioID))

    await queue.hydrate()
    await queue.awaitDrainCompletion()
    #expect(await queue.isChannelDrainingForTesting == false)

    let rows = try await store.fetchPendingSends(radioID: radioID)
    let row = try #require(rows.first { $0.messageID == pending.id })
    #expect(row.attemptCount == 1)
    #expect(try await store.fetchMessage(id: pending.id)?.status == .pending)
    await queue.shutdown()
  }

  @Test
  func `DM drain halts without spinning when session stops before send`() async throws {
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let radioID = UUID()
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID))
    let contact = ContactDTO.testContact(radioID: radioID)
    try await store.saveContact(contact)

    let transport = SimulatorMockTransport(respondsToCommands: true)
    let session = MeshCoreSession(transport: transport)
    try await session.start()
    await session.stop()

    let messageService = MessageService(session: session, dataStore: store, contactService: nil)
    let channelService = ChannelService(session: session, dataStore: store, rxLogService: nil)
    let queue = ChatSendQueueService(
      radioID: radioID,
      dataStore: store,
      messageService: messageService,
      channelService: channelService,
      reactionService: ReactionService()
    )

    let pending = try await messageService.createPendingMessage(text: "Stopped session DM", to: contact)
    let envelope = DirectMessageEnvelope(messageID: pending.id, contactID: contact.id)
    _ = try await store.insertPendingSendAssigningSequence(PendingSendDTO(envelope: envelope, radioID: radioID))

    await queue.hydrate()
    await queue.awaitDrainCompletion()
    #expect(await queue.isDMDrainingForTesting == false)

    let rows = try await store.fetchPendingSends(radioID: radioID)
    let row = try #require(rows.first { $0.messageID == pending.id })
    #expect(row.attemptCount == 1)
    #expect(try await store.fetchMessage(id: pending.id)?.status == .pending)
    await queue.shutdown()
  }

  @Test
  func `beginRetirement prevents attemptCount bump on subsequent drain`() async throws {
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let radioID = UUID()
    try await store.saveDevice(.testDevice(id: radioID, radioID: radioID))
    try await store.saveChannel(.testChannel(radioID: radioID, index: 0))

    let session = MeshCoreSession(transport: SimulatorMockTransport(respondsToCommands: true))
    let messageService = MessageService(session: session, dataStore: store, contactService: nil)
    let channelService = ChannelService(session: session, dataStore: store, rxLogService: nil)
    let queue = ChatSendQueueService(
      radioID: radioID,
      dataStore: store,
      messageService: messageService,
      channelService: channelService,
      reactionService: ReactionService()
    )

    let pending = try await messageService.createPendingChannelMessage(
      text: "Retired before drain",
      channelIndex: 0,
      radioID: radioID
    )
    let envelope = ChannelMessageEnvelope(
      messageID: pending.id,
      channelIndex: 0,
      isResend: false,
      messageText: pending.text,
      messageTimestamp: pending.timestamp,
      localNodeName: "Local"
    )
    try await queue.enqueueChannel(envelope)
    queue.beginRetirement()
    await queue.awaitDrainCompletion()
    await queue.shutdown()

    let rows = try await store.fetchPendingSends(radioID: radioID)
    let row = try #require(rows.first { $0.messageID == pending.id })
    #expect(row.attemptCount == 0)
  }
}
