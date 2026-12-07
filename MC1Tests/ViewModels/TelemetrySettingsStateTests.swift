import Foundation
@testable import MC1
@testable import MC1Services
import Observation
import Testing

@Suite("TelemetrySettingsState")
@MainActor
struct TelemetrySettingsStateTests {
  @Observable
  @MainActor
  final class DeviceBox {
    var device: DeviceDTO?
    init(_ device: DeviceDTO?) {
      self.device = device
    }
  }

  private func makeDevice(
    radioID: UUID = UUID(),
    base: UInt8 = 2,
    location: UInt8 = 0,
    environment: UInt8 = 0
  ) -> DeviceDTO {
    DeviceDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data(repeating: 0xB1, count: ProtocolLimits.publicKeySize),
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
    name: String,
    flags: UInt8
  ) -> ContactDTO {
    ContactDTO(
      id: id,
      radioID: radioID,
      publicKey: Data((0..<ProtocolLimits.publicKeySize).map { UInt8(($0 + name.utf8.count) & 0xFF) }),
      name: name,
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

  private func configure(
    _ state: TelemetrySettingsState,
    device: @escaping @MainActor () -> DeviceDTO?,
    connectionState: @escaping @MainActor () -> DeviceConnectionState = { .ready }
  ) {
    state.configure(
      settingsService: { nil },
      contactService: { nil },
      connectedDevice: device,
      connectionState: connectionState
    )
  }

  @Test
  func `location everyone prompts first captures base audience and cancel leaves stored mode unchanged`() async throws {
    let radioID = UUID()
    var device = makeDevice(radioID: radioID, base: 2, location: 0, environment: 0)
    var writes: [(TelemetryCategory, UInt8)] = []

    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { category, value in
      writes.append((category, value))
    }
    state.activate()

    state.selectAudience(.everyone, for: .location)
    let firstConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    #expect(firstConfirmation.baseAudience == .everyone)
    #expect(writes.isEmpty)
    #expect(!state.isSaving)

    state.cancelLocationEveryone(firstConfirmation)
    #expect(state.pendingLocationEveryoneConfirmation == nil)
    #expect(writes.isEmpty)

    device = makeDevice(radioID: radioID, base: 1, location: 0, environment: 0)
    state.selectAudience(.everyone, for: .location)
    let contactsConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    #expect(contactsConfirmation.baseAudience == .contacts)
    state.cancelLocationEveryone(contactsConfirmation)
    #expect(writes.isEmpty)

    device = makeDevice(radioID: radioID, base: 2, location: 0, environment: 0)
    state.selectAudience(.everyone, for: .location)
    let secondConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    state.confirmLocationEveryone(secondConfirmation)
    #expect(state.pendingLocationEveryoneConfirmation == nil)

    try await waitUntil("location mode write completes") {
      !state.isSaving && writes.count == 1
    }
    #expect(writes.first?.0 == .location)
    #expect(writes.first?.1 == TelemetryAudience.everyone.rawValue)
  }

  @Test
  func `disappear during mode write resets isSaving ignores stale failure and allows post return edits`() async throws {
    let radioID = UUID()
    let device = makeDevice(radioID: radioID, base: 2, location: 0, environment: 0)
    var writes: [(TelemetryCategory, UInt8)] = []
    var releaseFirstWrite: CheckedContinuation<Void, Error>?
    var firstEntered = false

    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { category, value in
      writes.append((category, value))
      if writes.count == 1 {
        firstEntered = true
        try await withCheckedThrowingContinuation { continuation in
          releaseFirstWrite = continuation
        }
      }
    }
    state.activate()

    state.selectAudience(.contacts, for: .base)
    try await waitUntil("first mode write starts") { firstEntered }
    #expect(state.isSaving)

    state.deactivate()
    #expect(!state.isSaving)

    state.activate()
    releaseFirstWrite?.resume(throwing: SettingsServiceError.sendFailed)
    await Task.yield()

    #expect(state.errorMessage == nil)
    #expect(!state.isSaving)

    state.selectAudience(.everyone, for: .location)
    let confirmation = try #require(state.pendingLocationEveryoneConfirmation)
    state.confirmLocationEveryone(confirmation)
    try await waitUntil("post-return edit finishes") {
      !state.isSaving && writes.count == 2
    }
    #expect(writes[1].0 == .location)
    #expect(writes[1].1 == TelemetryAudience.everyone.rawValue)
    #expect(state.errorMessage == nil)
  }

  @Test
  func `mid repair disappear stops before next contact and post return repair completes`() async throws {
    let radioID = UUID()
    var device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 1)
    let idA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let idB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    var storedContacts = [
      makeChatContact(id: idB, radioID: radioID, name: "Bob", flags: 0x08),
      makeChatContact(id: idA, radioID: radioID, name: "Alice", flags: 0x04)
    ]

    var repairedIDs: [UUID] = []
    var holdFirstRepair = true
    var releaseFirstRepair: CheckedContinuation<Void, Never>?

    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { _, value in
      device = makeDevice(radioID: radioID, base: value, location: 1, environment: 1)
    }
    state.fetchContactsForTesting = { _ in storedContacts }
    state.setPermissionsForTesting = { contactID, bits in
      repairedIDs.append(contactID)
      if holdFirstRepair {
        holdFirstRepair = false
        await withCheckedContinuation { continuation in
          releaseFirstRepair = continuation
        }
      }
      if let idx = storedContacts.firstIndex(where: { $0.id == contactID }) {
        storedContacts[idx] = makeChatContact(
          id: storedContacts[idx].id,
          radioID: radioID,
          name: storedContacts[idx].name,
          flags: bits.rawValue
        )
        return storedContacts[idx]
      }
      throw ContactServiceError.contactNotFound
    }

    state.activate()
    state.selectAudience(.contacts, for: .base)

    try await waitUntil("first repair starts") { repairedIDs == [idA] }
    state.deactivate()
    #expect(!state.isSaving)

    releaseFirstRepair?.resume()
    await Task.yield()
    await Task.yield()
    #expect(repairedIDs == [idA])

    device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 1)
    state.activate()
    state.selectAudience(.contacts, for: .base)

    try await waitUntil("post-return repair finishes") {
      !state.isSaving && repairedIDs.contains(idB)
    }
    #expect(repairedIDs == [idA, idB])
    #expect(storedContacts.allSatisfy { ($0.flags & ContactFlags.telemetryBase.rawValue) != 0 })
  }

  @Test
  func `lagged connectedDevice holding preWriteModes allows repair to complete`() async throws {
    let radioID = UUID()
    var device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 0)
    let idA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let idB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let contacts = [
      makeChatContact(id: idA, radioID: radioID, name: "Alice", flags: 0x04),
      makeChatContact(id: idB, radioID: radioID, name: "Bob", flags: 0x04)
    ]

    var repairedIDs: [UUID] = []
    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { _, _ in }
    state.fetchContactsForTesting = { _ in contacts }
    state.setPermissionsForTesting = { contactID, bits in
      repairedIDs.append(contactID)
      if contactID == idA {
        device = makeDevice(radioID: radioID, base: 1, location: 1, environment: 0)
      }
      return makeChatContact(id: contactID, radioID: radioID, name: "Updated", flags: bits.rawValue)
    }

    state.activate()
    state.selectAudience(.contacts, for: .base)

    try await waitUntil("both contacts repair despite lagged device update") {
      !state.isSaving && repairedIDs == [idA, idB]
    }
    #expect(state.errorMessage == nil)
  }

  @Test
  func `external mode divergence stops repair after observed target and on unrelated jump`() async throws {
    let radioID = UUID()
    var device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 0)
    let idA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let idB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let contacts = [
      makeChatContact(id: idA, radioID: radioID, name: "Alice", flags: 0x04),
      makeChatContact(id: idB, radioID: radioID, name: "Bob", flags: 0x04)
    ]

    var repairedIDs: [UUID] = []
    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { _, value in
      device = makeDevice(radioID: radioID, base: value, location: 1, environment: 0)
    }
    state.fetchContactsForTesting = { _ in contacts }
    state.setPermissionsForTesting = { contactID, bits in
      repairedIDs.append(contactID)
      device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 0)
      return makeChatContact(id: contactID, radioID: radioID, name: "Updated", flags: bits.rawValue)
    }

    state.activate()
    state.selectAudience(.contacts, for: .base)
    try await waitUntil("repair stops after divergence") { !state.isSaving }
    #expect(repairedIDs == [idA])

    repairedIDs = []
    device = makeDevice(radioID: radioID, base: 2, location: 1, environment: 0)
    state.writeModeForTesting = { _, _ in
      device = makeDevice(radioID: radioID, base: 0, location: 1, environment: 0)
    }
    state.selectAudience(.contacts, for: .base)
    try await waitUntil("repair stops on unrelated mode jump") { !state.isSaving }
    #expect(repairedIDs.isEmpty)
  }

  @Test
  func `radioID change or non-ready connection stops repair mid loop`() async throws {
    let radioA = UUID()
    let radioB = UUID()
    var device = makeDevice(radioID: radioA, base: 2, location: 1, environment: 0)
    var connectionState: DeviceConnectionState = .ready
    let idA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let idB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let contacts = [
      makeChatContact(id: idA, radioID: radioA, name: "Alice", flags: 0x04),
      makeChatContact(id: idB, radioID: radioA, name: "Bob", flags: 0x04)
    ]

    var repairedIDs: [UUID] = []
    let state = TelemetrySettingsState()
    configure(state, device: { device }, connectionState: { connectionState })
    state.writeModeForTesting = { _, value in
      device = makeDevice(radioID: radioA, base: value, location: 1, environment: 0)
    }
    state.fetchContactsForTesting = { _ in contacts }
    state.setPermissionsForTesting = { contactID, bits in
      repairedIDs.append(contactID)
      device = makeDevice(radioID: radioB, base: 1, location: 1, environment: 0)
      return makeChatContact(id: contactID, radioID: radioA, name: "Updated", flags: bits.rawValue)
    }

    state.activate()
    state.selectAudience(.contacts, for: .base)
    try await waitUntil("repair stops on radioID change") { !state.isSaving }
    #expect(repairedIDs == [idA])

    repairedIDs = []
    device = makeDevice(radioID: radioA, base: 2, location: 1, environment: 0)
    state.setPermissionsForTesting = { contactID, bits in
      repairedIDs.append(contactID)
      connectionState = .syncing
      return makeChatContact(id: contactID, radioID: radioA, name: "Updated", flags: bits.rawValue)
    }
    state.selectAudience(.contacts, for: .base)
    try await waitUntil("repair stops on non-ready connection") { !state.isSaving }
    #expect(repairedIDs == [idA])
  }

  @Test
  func `configuration invalidates pre-configure readers and tracks live device updates`() async {
    let box = DeviceBox(makeDevice(base: 1, location: 0, environment: 0))
    let state = TelemetrySettingsState()

    await confirmation("Pre-configure reader invalidated") { changed in
      let initialState = withObservationTracking {
        (state.displayedModes, state.showsContactsSection)
      } onChange: {
        changed()
      }
      #expect(initialState.0 == TelemetryModes())
      #expect(!initialState.1)

      configure(state, device: { box.device })
      #expect(state.displayedModes == TelemetryModes(base: 1, location: 0, environment: 0))
      #expect(state.showsContactsSection)
    }

    await confirmation("Live device update invalidated") { changed in
      let trackedAfterConfigure = withObservationTracking {
        state.audience(for: .location)
      } onChange: {
        changed()
      }
      #expect(trackedAfterConfigure == .off)

      box.device = makeDevice(base: 1, location: 1, environment: 0)
      #expect(state.audience(for: .location) == .contacts)
    }
  }

  @Test
  func `clearing presentation item before Share action still writes once and ignores cancel or stale tokens`() async throws {
    let radioA = UUID()
    let radioB = UUID()
    var device = makeDevice(radioID: radioA, base: 2, location: 0, environment: 0)
    var writes: [(TelemetryCategory, UInt8)] = []

    let state = TelemetrySettingsState()
    configure(state, device: { device })
    state.writeModeForTesting = { category, value in
      writes.append((category, value))
    }
    state.activate()

    state.selectAudience(.everyone, for: .location)
    let shareConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    state.pendingLocationEveryoneConfirmation = nil
    state.confirmLocationEveryone(shareConfirmation)
    try await waitUntil("location write completes after pre-action dismissal") {
      !state.isSaving && writes.count == 1
    }
    state.confirmLocationEveryone(shareConfirmation)
    await Task.yield()
    #expect(writes.count == 1)

    state.selectAudience(.everyone, for: .location)
    let cancelledConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    state.pendingLocationEveryoneConfirmation = nil
    state.cancelLocationEveryone(cancelledConfirmation)
    state.confirmLocationEveryone(cancelledConfirmation)
    await Task.yield()
    #expect(writes.count == 1)

    state.selectAudience(.everyone, for: .location)
    let expiredGenerationConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    state.deactivate()
    state.activate()
    state.confirmLocationEveryone(expiredGenerationConfirmation)
    await Task.yield()
    #expect(writes.count == 1)

    state.selectAudience(.everyone, for: .location)
    let staleRadioConfirmation = try #require(state.pendingLocationEveryoneConfirmation)
    device = makeDevice(radioID: radioB, base: 2, location: 0, environment: 0)
    state.confirmLocationEveryone(staleRadioConfirmation)
    await Task.yield()
    #expect(writes.count == 1)
  }

  @Test
  func `settingsFooterLines omit sensors off and tailor everyone lines to battery audience`() {
    let contactsLimited = TelemetryModes(base: 1, location: 2, environment: 0)
    #expect(
      TelemetryCategory.settingsFooterLines(for: contactsLimited) == [
        L10n.Settings.Telemetry.Requests.contacts,
        L10n.Settings.Telemetry.Location.everyoneLimited
      ]
    )

    let contactsBothEveryone = TelemetryModes(base: 1, location: 2, environment: 2)
    #expect(
      TelemetryCategory.settingsFooterLines(for: contactsBothEveryone) == [
        L10n.Settings.Telemetry.Requests.contacts,
        L10n.Settings.Telemetry.Location.everyoneLimited,
        L10n.Settings.Telemetry.Sensors.everyoneLimited
      ]
    )

    let openBothEveryone = TelemetryModes(base: 2, location: 2, environment: 2)
    #expect(
      TelemetryCategory.settingsFooterLines(for: openBothEveryone) == [
        L10n.Settings.Telemetry.Requests.everyone,
        L10n.Settings.Telemetry.Location.everyone,
        L10n.Settings.Telemetry.Sensors.everyone
      ]
    )
  }
}
