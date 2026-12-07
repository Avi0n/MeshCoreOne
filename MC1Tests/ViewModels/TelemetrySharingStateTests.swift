import Foundation
@testable import MC1
@testable import MC1Services
import Observation
import Testing

@Suite("TelemetrySharingState")
@MainActor
struct TelemetrySharingStateTests {
  @Observable
  @MainActor
  final class DeviceBox {
    var device: DeviceDTO?
    init(_ device: DeviceDTO?) {
      self.device = device
    }
  }

  private func makeDevice(
    radioID: UUID,
    base: UInt8 = 1,
    location: UInt8 = 1,
    environment: UInt8 = 0
  ) -> DeviceDTO {
    DeviceDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0xC2, count: ProtocolLimits.publicKeySize),
      nodeName: "Relay",
      firmwareVersion: 14,
      firmwareVersionString: "1.15.0",
      manufacturerName: "Test",
      buildDate: "2026-01-01",
      maxContacts: 100,
      maxChannels: 8,
      frequency: 915_000,
      bandwidth: 250_000,
      spreadingFactor: 10,
      codingRate: 5,
      txPower: 20,
      maxTxPower: 20,
      latitude: 0,
      longitude: 0,
      blePin: 0,
      clientRepeat: false,
      manualAddContacts: false,
      multiAcks: 2,
      telemetryModeBase: base,
      telemetryModeLoc: location,
      telemetryModeEnv: environment,
      advertLocationPolicy: 0,
      lastConnected: Date(),
      lastContactSync: 0,
      isActive: true,
      ocvPreset: nil,
      customOCVArrayString: nil
    )
  }

  private func makeChatContact(
    id: UUID = UUID(),
    radioID: UUID,
    flags: UInt8
  ) -> ContactDTO {
    ContactDTO(
      id: id,
      radioID: radioID,
      publicKey: Data(repeating: 0xA3, count: ProtocolLimits.publicKeySize),
      name: "Mara Chen",
      typeRawValue: ContactType.chat.rawValue,
      flags: flags,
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

  @Test
  func `offline load via dataStore renders unavailable rows and transition to ready enables switches`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createContainer(inMemory: true)
    let persistence = PersistenceStore(modelContainer: store)
    let contact = makeChatContact(radioID: radioID, flags: 0x06)
    try await persistence.saveContact(contact)

    var device: DeviceDTO?
    var connectionState: DeviceConnectionState = .disconnected

    let state = TelemetrySharingState(contactID: contact.id)
    state.configure(
      contactService: { nil },
      dataStore: { persistence },
      connectedDevice: { device },
      connectionState: { connectionState }
    )
    state.activate()
    await state.reload()

    #expect(state.contact?.id == contact.id)
    #expect(state.displayedFlags == 0x06)
    #expect(state.matchingDeviceModes == nil)
    for category in TelemetryCategory.allCases {
      #expect(!state.showsSwitch(for: category))
      #expect(state.statusText(for: category) == L10n.Settings.Telemetry.Sharing.unavailable)
    }

    device = makeDevice(radioID: UUID(), base: 1, location: 1, environment: 0)
    connectionState = .ready
    #expect(state.matchingDeviceModes == nil)
    #expect(!state.showsSwitch(for: .base))
    #expect(state.statusText(for: .base) == L10n.Settings.Telemetry.Sharing.unavailable)

    device = makeDevice(radioID: radioID, base: 1, location: 1, environment: 0)
    await state.reload()
    #expect(state.showsSwitch(for: .base))
    #expect(state.showsSwitch(for: .location))
    #expect(!state.showsSwitch(for: .environment))
    #expect(state.statusText(for: .environment) == TelemetryAudience.off.localizedTitle)
    #expect(state.isGranted(for: .base))
    #expect(state.isGranted(for: .location))
  }

  @Test
  func `tab switch deactivate and activate clears optimistic saving ignores stale result and reloads persisted flags`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createContainer(inMemory: true)
    let persistence = PersistenceStore(modelContainer: store)
    let contact = makeChatContact(radioID: radioID, flags: 0x02)
    try await persistence.saveContact(contact)

    let device = makeDevice(radioID: radioID, base: 1, location: 1, environment: 1)
    let state = TelemetrySharingState(contactID: contact.id)
    state.configure(
      contactService: { nil },
      dataStore: { persistence },
      connectedDevice: { device },
      connectionState: { .ready }
    )

    var writeEntered = false
    var releaseWrite: CheckedContinuation<ContactDTO, Error>?
    state.setPermissionsForTesting = { _, _ in
      writeEntered = true
      return try await withCheckedThrowingContinuation { continuation in
        releaseWrite = continuation
      }
    }

    state.activate()
    await state.reload()
    #expect(state.displayedFlags == 0x02)

    state.setCategory(.location, granted: true)
    try await waitUntil("toggle write begins") { writeEntered }
    #expect(state.isSaving)
    #expect(state.displayedFlags == 0x06)

    state.deactivate()
    #expect(!state.isSaving)

    _ = try await persistence.updateContactTelemetryPermissions(
      contactID: contact.id,
      telemetryBits: ContactFlags(rawValue: 0x0A)
    )

    state.activate()
    await state.reload()
    #expect(state.displayedFlags == 0x0A)
    #expect(!state.isSaving)

    releaseWrite?.resume(returning: makeChatContact(id: contact.id, radioID: radioID, flags: 0x06))
    await Task.yield()
    await Task.yield()

    #expect(state.displayedFlags == 0x0A)
    #expect(state.errorMessage == nil)
    #expect(!state.isSaving)
  }

  @Test
  func `configuration invalidates pre-configure readers and tracks live device updates`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createContainer(inMemory: true)
    let persistence = PersistenceStore(modelContainer: store)
    let contact = makeChatContact(radioID: radioID, flags: 0x06)
    try await persistence.saveContact(contact)

    let box = DeviceBox(makeDevice(radioID: radioID, base: 1, location: 1, environment: 0))
    let state = TelemetrySharingState(contactID: contact.id)

    await confirmation("Pre-configure reader invalidated") { changed in
      let initialDevice = withObservationTracking {
        (state.connectedDevice, state.matchingDeviceModes)
      } onChange: {
        changed()
      }
      #expect(initialDevice.0 == nil)
      #expect(initialDevice.1 == nil)

      state.configure(
        contactService: { nil },
        dataStore: { persistence },
        connectedDevice: { box.device },
        connectionState: { .ready }
      )
    }

    state.activate()
    await state.reload()
    #expect(state.matchingDeviceModes == TelemetryModes(base: 1, location: 1, environment: 0))

    await confirmation("Live device update invalidated") { changed in
      let tracked = withObservationTracking {
        state.showsSwitch(for: .location)
      } onChange: {
        changed()
      }
      #expect(tracked)

      box.device = makeDevice(radioID: radioID, base: 1, location: 0, environment: 0)
      #expect(!state.showsSwitch(for: .location))
    }
  }

  @Test
  func `statusText reflects base gating and dependent everyone status`() async throws {
    let radioID = UUID()
    let store = try await PersistenceStore.createContainer(inMemory: true)
    let persistence = PersistenceStore(modelContainer: store)
    var contact = makeChatContact(radioID: radioID, flags: 0x00)
    try await persistence.saveContact(contact)

    var device = makeDevice(radioID: radioID, base: 0, location: 2, environment: 2)
    let state = TelemetrySharingState(contactID: contact.id)
    state.configure(
      contactService: { nil },
      dataStore: { persistence },
      connectedDevice: { device },
      connectionState: { .ready }
    )
    state.activate()
    await state.reload()

    for category in TelemetryCategory.allCases {
      #expect(state.statusText(for: category) == TelemetryAudience.off.localizedTitle)
    }

    device = makeDevice(radioID: radioID, base: 1, location: 1, environment: 2)
    #expect(state.statusText(for: .environment) == L10n.Settings.Telemetry.Sharing.requiresBattery)

    _ = try await persistence.updateContactTelemetryPermissions(
      contactID: contact.id,
      telemetryBits: .telemetryBase
    )
    await state.reload()
    #expect(state.statusText(for: .environment) == L10n.Settings.Telemetry.Sharing.included)

    device = makeDevice(radioID: radioID, base: 2, location: 0, environment: 2)
    contact = try #require(state.contact)
    #expect(contact.id == state.contact?.id)
    #expect(state.statusText(for: .base) == TelemetryAudience.everyone.localizedTitle)
    #expect(state.statusText(for: .location) == TelemetryAudience.off.localizedTitle)
    #expect(state.statusText(for: .environment) == TelemetryAudience.everyone.localizedTitle)
  }
}
