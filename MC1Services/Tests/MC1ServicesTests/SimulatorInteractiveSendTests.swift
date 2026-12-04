import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("Simulator interactive sends", .timeLimit(.minutes(1)))
@MainActor
struct SimulatorInteractiveSendTests {
  @Test
  func `simulator connect drains pre-existing pending channel send and supports interactive sends`() async throws {
    let env = try ConnectionManager.createForPairingTesting()
    defer { env.cleanup() }
    let manager = env.manager

    let radioID = MockDataProvider.simulatorDeviceID
    let preExistingID = UUID()
    let preExisting = Message(
      id: preExistingID,
      radioID: radioID,
      channelIndex: MockDataProvider.publicChannelIndex,
      text: "Persisted across simulator launches",
      timestamp: UInt32(Date().timeIntervalSince1970),
      directionRawValue: MessageDirection.outgoing.rawValue,
      statusRawValue: MessageStatus.pending.rawValue
    )
    try await manager.persistenceStore.saveMessage(MessageDTO(from: preExisting))
    _ = try await manager.persistenceStore.insertPendingSendAssigningSequence(
      PendingSendDTO(
        envelope: ChannelMessageEnvelope(
          messageID: preExistingID,
          channelIndex: MockDataProvider.publicChannelIndex,
          isResend: false,
          messageText: preExisting.text,
          messageTimestamp: preExisting.timestamp,
          localNodeName: MockDataProvider.simulatorDevice.nodeName
        ),
        radioID: radioID
      )
    )

    _ = try await manager.simulatorConnect()
    do {
      let services = try #require(manager.services)
      try await waitUntil("pre-existing channel pending send should settle to sent") {
        let message = try? await manager.persistenceStore.fetchMessage(id: preExistingID)
        let rows = await (try? manager.persistenceStore.fetchPendingSends(radioID: radioID)) ?? []
        return message?.status == .sent && rows.isEmpty
      }

      let publicChannel = try #require(
        try await manager.persistenceStore.fetchChannel(radioID: radioID, index: MockDataProvider.publicChannelIndex)
      )
      let channelAdmission = try await services.chatSendQueueService.enqueueChannelMessage(
        text: "Interactive channel hello",
        to: publicChannel,
        localNodeName: MockDataProvider.simulatorDevice.nodeName
      )
      guard case let .queued(channelMessage) = channelAdmission else {
        Issue.record("Expected queued channel admission")
        await manager.disconnect(reason: .userInitiated)
        return
      }

      try await waitUntil("interactive channel message should reach sent") {
        let message = try? await manager.persistenceStore.fetchMessage(id: channelMessage.id)
        let rows = await (try? manager.persistenceStore.fetchPendingSends(radioID: radioID)) ?? []
        return message?.status == .sent && rows.isEmpty
      }

      let reactionTarget = try #require(try await manager.persistenceStore.fetchMessage(id: channelMessage.id))
      let reactionMessage = try #require(
        try await services.chatSendQueueService.enqueueReaction(
          to: reactionTarget,
          emoji: "👍",
          senderName: MockDataProvider.simulatorDevice.nodeName
        )
      )
      try await waitUntil("interactive channel reaction should reach sent") {
        let message = try? await manager.persistenceStore.fetchMessage(id: reactionMessage.id)
        let rows = await (try? manager.persistenceStore.fetchPendingSends(radioID: radioID)) ?? []
        return message?.status == .sent && rows.isEmpty
      }

      let alice = try #require(try await manager.persistenceStore.fetchContact(id: MockDataProvider.aliceChenID))
      let dmAdmission = try await services.chatSendQueueService.enqueueDirectMessage(
        text: "Interactive DM hello",
        to: alice
      )
      guard case let .queued(dmMessage) = dmAdmission else {
        Issue.record("Expected queued DM admission")
        await manager.disconnect(reason: .userInitiated)
        return
      }

      try await waitUntil("interactive DM should reach delivered") {
        let message = try? await manager.persistenceStore.fetchMessage(id: dmMessage.id)
        let rows = await (try? manager.persistenceStore.fetchPendingSends(radioID: radioID)) ?? []
        return message?.status == .delivered && rows.isEmpty
      }
    } catch {
      await manager.disconnect(reason: .userInitiated)
      throw error
    }
    await manager.disconnect(reason: .userInitiated)
  }
}
