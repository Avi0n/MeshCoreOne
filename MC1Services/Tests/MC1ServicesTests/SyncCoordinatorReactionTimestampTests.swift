import Foundation
@testable import MC1Services
import Testing

@Suite("SyncCoordinator Reaction Timestamp Tests")
@MainActor
struct SyncCoordinatorReactionTimestampTests {
  private static let channelIndex: UInt8 = 0
  private static let localNodeName = "Local"
  private static let senderNodeName = "Contact"
  private static let reactionText = "r:a1b2:00"

  @Test
  func `Maximum channel receive timestamp does not overflow reaction window`() async throws {
    let store = MockPersistenceStore()
    let radioID = UUID()
    let session = MeshCoreSession(transport: MockMeshTransport())
    let services = try await ServiceContainer.forTesting(session: session, radioID: radioID)
    let dependencies = services.syncDependencies.with(dataStore: store, messagePollingService: MockMessagePollingService())
    let coordinator = SyncCoordinator()

    let consumed = await coordinator.handleChannelReaction(
      text: Self.reactionText,
      channelIndex: Self.channelIndex,
      senderNodeName: Self.senderNodeName,
      selfNodeName: Self.localNodeName,
      receiveTime: Date(timeIntervalSince1970: Double(UInt32.max)),
      radioID: radioID,
      dependencies: dependencies
    )

    #expect(consumed)
    #expect(await store.savedReactions.isEmpty)
  }
}
