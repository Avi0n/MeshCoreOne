import Foundation
@testable import MC1Services
import MeshCoreTestSupport
import Testing

@Suite("SyncCoordinator Reaction Timestamp Tests")
@MainActor
struct SyncCoordinatorReactionTimestampTests {
  private static let channelIndex: UInt8 = 0
  private static let localNodeName = "Local"
  private static let senderNodeName = "Contact"

  @Test
  func `Channel reaction matches a stored message older than five minutes`() async throws {
    let radioID = UUID()
    let session = MeshCoreSession(transport: SimulatorMockTransport())
    let services = try await ServiceContainer.forTesting(session: session, radioID: radioID)
    defer { Task { await services.tearDown() } }

    let oldTimestamp: UInt32 = 1_700_000_000
    let message = MessageDTO.testChannelMessage(
      radioID: radioID,
      channelIndex: Self.channelIndex,
      text: "Old channel message",
      timestamp: oldTimestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(oldTimestamp)),
      direction: .incoming,
      status: .delivered,
      senderNodeName: Self.senderNodeName
    )
    try await services.dataStore.saveMessage(message)

    let reactionText = services.reactionService.buildReactionText(
      emoji: "👍",
      targetSender: Self.senderNodeName,
      targetText: message.text,
      targetTimestamp: message.reactionTimestamp
    )
    let consumed = await SyncCoordinator().handleChannelReaction(
      text: reactionText,
      channelIndex: Self.channelIndex,
      senderNodeName: "Reactor",
      selfNodeName: Self.localNodeName,
      radioID: radioID,
      dependencies: services.syncDependencies
    )

    #expect(consumed)
    #expect(try await services.dataStore.fetchReactions(for: message.id).count == 1)
  }
}
