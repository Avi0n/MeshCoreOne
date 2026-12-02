import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("Standalone identity import")
@MainActor
struct StandaloneIdentityImportTests {
  @Test
  func `standalone importIdentity reconciles onto a Ghost Radio ID, disconnects rooms, and drops stale VContact`() async throws {
    try await ConnectionRadioHandoffHarness.withHarness { harness in
      try await CanonicalIdentityFixture.prepareGhost(in: harness)
      let activeRoom = try await harness.addMembership(radioID: harness.deviceA.radioID, connected: true)
      let staleVKey = try #require(VContactIdentity.publicKey(forSelfPublicKey: harness.deviceA.publicKey))
      let staleVContact = ContactDTO.testContact(
        radioID: harness.deviceA.radioID,
        publicKey: staleVKey,
        typeRawValue: ContactType.chat.rawValue
      )
      try await harness.manager.persistenceStore.saveContact(staleVContact)

      try await harness.connectBluetooth()
      await harness.bluetooth.setIdentityImportPublicKey(CanonicalIdentityFixture.publicKey)

      try await harness.manager.importIdentity(CanonicalIdentityFixture.privateKey)

      #expect(harness.manager.connectionState == .ready)
      #expect(harness.manager.connectedDevice?.radioID == harness.deviceB.radioID)
      #expect(harness.manager.connectedDevice?.publicKey == CanonicalIdentityFixture.publicKey)
      #expect(try await !harness.isConnected(activeRoom))
      #expect(try await harness.manager.persistenceStore.fetchContact(
        radioID: harness.deviceA.radioID, publicKey: staleVKey
      ) == nil)
      #expect(try await harness.manager.services?.settingsService.getTime() != nil)
    }
  }

  @Test
  func `standalone importIdentity rejects while node config import is running without disturbing the live connection`() async throws {
    try await ConnectionRadioHandoffHarness.withHarness(maxChannels: 2) { harness in
      try await harness.connectBluetooth()
      let source = try #require(harness.manager.currentConnection)
      await harness.bluetooth.holdReplies(for: .setChannel)
      let channelSecret = String(repeating: "AB", count: ProtocolLimits.channelSecretSize)
      let configImport = harness.track(Task {
        try await source.services.nodeConfigService.importConfig(
          MeshCoreNodeConfig(channels: [.init(name: "Ops", secret: channelSecret)]),
          sections: ConfigSections(channels: true),
          radioID: harness.deviceA.radioID
        )
      })
      try await waitUntil("config import should park on held channel write") {
        await harness.bluetooth.heldReplyCount(for: .setChannel) == 1
      }

      do {
        try await harness.manager.importIdentity(CanonicalIdentityFixture.privateKey)
        Issue.record("Expected standalone importIdentity to throw ConnectionError.notConnected")
      } catch ConnectionError.notConnected {}
      #expect(harness.manager.isCurrent(source))
      #expect(harness.manager.connectedDevice?.radioID == harness.deviceA.radioID)

      await harness.bluetooth.releaseReplies(for: .setChannel)
      try await configImport.value
      #expect(try await harness.manager.services?.settingsService.getTime() != nil)
    }
  }

  @Test
  func `failed standalone importIdentity disconnects cleanly, clears intent, and fires onConnectionLost once`() async throws {
    try await ConnectionRadioHandoffHarness.withHarness { harness in
      try await harness.connectBluetooth()
      var lostReceipts: [ConnectionLossReceipt] = []
      harness.manager.onConnectionLost = { receipt in
        lostReceipts.append(receipt)
      }
      await harness.bluetooth.rejectNext(.importPrivateKey)

      await #expect(throws: (any Error).self) {
        try await harness.manager.importIdentity(CanonicalIdentityFixture.privateKey)
      }

      #expect(lostReceipts.count == 1)
      #expect(harness.manager.services == nil)
      #expect(harness.manager.connectionState == .disconnected)
      #expect(!harness.manager.connectionIntent.wantsConnection)
    }
  }

  @Test
  func `failed runIdentityRecovery rebuild disconnects cleanly and fires onConnectionLost`() async throws {
    try await ConnectionRadioHandoffHarness.withHarness { harness in
      try await CanonicalIdentityFixture.prepareGhost(in: harness)
      try await harness.connectBluetooth()
      let recovery = try await IdentityRecoveryFixture.interrupt(harness)
      var lostReceipts: [ConnectionLossReceipt] = []
      harness.manager.onConnectionLost = { receipt in
        lostReceipts.append(receipt)
      }
      await harness.bluetooth.rejectNext(.appStart)

      await #expect(throws: (any Error).self) {
        _ = try await harness.manager.retryIdentityImport(
          confirmation: recovery,
          privateKey: CanonicalIdentityFixture.privateKey
        )
      }

      #expect(lostReceipts.count == 1)
      #expect(harness.manager.services == nil)
      #expect(harness.manager.connectionState == .disconnected)
      #expect(!harness.manager.connectionIntent.wantsConnection)
    }
  }
}
