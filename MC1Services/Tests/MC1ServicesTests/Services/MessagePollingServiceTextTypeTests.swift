import Foundation
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("MessagePollingService text type routing")
struct MessagePollingServiceTextTypeTests {
  actor HandlerHits {
    var contact = 0
    var cli = 0

    func recordContact() {
      contact += 1
    }

    func recordCLI() {
      cli += 1
    }
  }

  private func makeMessage(textType: UInt8) -> ContactMessage {
    ContactMessage(
      senderPublicKeyPrefix: Data(repeating: 0xAB, count: 6),
      pathLength: 0,
      textType: textType,
      senderTimestamp: Date(),
      signature: nil,
      text: "get cad",
      snr: nil
    )
  }

  private func runRouting(textType: UInt8) async throws -> HandlerHits {
    let radioID = UUID()
    let session = MockMeshCoreSession()
    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let polling = MessagePollingService(session: session, dataStore: store)
    let hits = HandlerHits()

    await polling.setContactMessageHandler { _, _, _, _, _ in
      await hits.recordContact()
    }
    await polling.setCLIMessageHandler { _, _ in
      await hits.recordCLI()
    }
    await polling.startMessageEventMonitoring(radioID: radioID)

    try await waitUntil("polling should subscribe to session events") {
      await session.eventSubscriptionCount == 1
    }

    await session.yieldEvent(.contactMessageReceived(makeMessage(textType: textType)))

    try await waitUntil("a message handler should run") {
      await hits.contact + hits.cli == 1
    }

    await polling.stopMessageEventMonitoring()
    await session.finishEventStreams()
    return hits
  }

  @Test
  func `cliCommand invokes contact handler not CLI handler`() async throws {
    let hits = try await runRouting(textType: 0x03)
    #expect(await hits.contact == 1)
    #expect(await hits.cli == 0)
  }

  @Test
  func `cliData still invokes CLI handler`() async throws {
    let hits = try await runRouting(textType: 0x01)
    #expect(await hits.contact == 0)
    #expect(await hits.cli == 1)
  }

  @Test
  func `resumeAutoFetch drains backlog left after a failed pollAllMessages`() async throws {
    let radioID = UUID()
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10)
    )
    let start = Task { try await session.start() }
    try await waitUntil { await transport.sentData.count == 1 }
    var selfInfo = Data([ResponseCode.selfInfo.rawValue, 1, 20, 22])
    selfInfo.append(Data(repeating: 0x11, count: 32))
    selfInfo.append(Data(repeating: 0, count: 12))
    selfInfo.append(contentsOf: [0x38, 0xF6, 0x0D, 0, 0x48, 0xE8, 1, 0, 7, 5])
    await transport.simulateReceive(selfInfo)
    try await start.value
    await transport.clearSentData()

    let store = try await PersistenceStore.createTestDataStore(radioID: radioID)
    let polling = MessagePollingService(session: session, dataStore: store)
    let delivered = ChannelMessageRecorder()
    await polling.setChannelMessageHandler { message, _, _, _, _, _ in
      await delivered.append(message.text)
    }

    await polling.startAutoFetch(radioID: radioID)
    try await waitUntil { await transport.sentData.count == 1 }
    await transport.simulateReceive(Data([ResponseCode.noMoreMessages.rawValue]))
    try await waitUntil { await session.autoMessageDrainStateForTest.task == nil }

    await polling.pauseAutoFetch()
    await transport.clearSentData()

    let pollTask = Task { try await polling.pollAllMessages() }
    try await waitUntil { await transport.sentData.count == 1 }
    await transport.simulateError(code: 1)
    _ = try? await pollTask.value

    await polling.resumeAutoFetch()
    try await waitUntil("resumeAutoFetch must drain queued FIFO after failed pollAllMessages") {
      await transport.sentData.count == 2
    }
    var channelFrame = Data([ResponseCode.channelMessageReceivedV3.rawValue, 32, 0, 0, 0, 0, 0])
    let now = UInt32(Date().timeIntervalSince1970)
    channelFrame.append(contentsOf: withUnsafeBytes(of: now.littleEndian) { Data($0) })
    channelFrame.append(Data("Ada: missed during resync".utf8))
    await transport.simulateReceive(channelFrame)
    try await waitUntil("follow-up drain poll") { await transport.sentData.count == 3 }
    await transport.simulateReceive(Data([ResponseCode.noMoreMessages.rawValue]))
    try await waitUntil("drained message reaches channel handler") {
      await delivered.texts == ["Ada: missed during resync"]
    }

    await polling.stopAutoFetch()
    await session.stop()
  }
}

private actor ChannelMessageRecorder {
  private(set) var texts: [String] = []

  func append(_ text: String) {
    texts.append(text)
  }
}
