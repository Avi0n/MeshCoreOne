import Foundation
import MC1Services

@Observable
@MainActor
final class TelemetrySharingState {
  let contactID: UUID

  private(set) var contact: ContactDTO?
  var displayedFlags: UInt8 = 0
  var isSaving = false
  var errorMessage: String?

  private(set) var isActive = false
  private(set) var activeGeneration = 0
  @ObservationIgnored private var latestEditID = UUID()

  @ObservationIgnored private var contactServiceProvider: @MainActor () -> ContactService? = { nil }
  @ObservationIgnored private var dataStoreProvider: @MainActor () -> PersistenceStore? = { nil }
  private var connectedDeviceProvider: @MainActor () -> DeviceDTO? = { nil }
  private var connectionStateProvider: @MainActor () -> DeviceConnectionState = { .disconnected }

  #if DEBUG
    @ObservationIgnored var fetchContactForTesting: (@MainActor (UUID) async throws -> ContactDTO?)?
    @ObservationIgnored var setPermissionsForTesting: (@MainActor (UUID, ContactFlags) async throws -> ContactDTO)?
  #endif

  init(contactID: UUID) {
    self.contactID = contactID
  }

  var contactService: ContactService? {
    contactServiceProvider()
  }

  var dataStore: PersistenceStore? {
    dataStoreProvider()
  }

  var connectedDevice: DeviceDTO? {
    connectedDeviceProvider()
  }

  var connectionState: DeviceConnectionState {
    connectionStateProvider()
  }

  var matchingDeviceModes: TelemetryModes? {
    guard let contact, let device = connectedDevice, device.radioID == contact.radioID else {
      return nil
    }
    return device.telemetryModes
  }

  func configure(
    contactService: @escaping @MainActor () -> ContactService?,
    dataStore: @escaping @MainActor () -> PersistenceStore?,
    connectedDevice: @escaping @MainActor () -> DeviceDTO?,
    connectionState: @escaping @MainActor () -> DeviceConnectionState
  ) {
    contactServiceProvider = contactService
    dataStoreProvider = dataStore
    connectedDeviceProvider = connectedDevice
    connectionStateProvider = connectionState
  }

  func activate() {
    activeGeneration += 1
    isActive = true
  }

  func deactivate() {
    activeGeneration += 1
    isActive = false
    isSaving = false
  }

  func showsSwitch(for category: TelemetryCategory) -> Bool {
    guard let modes = matchingDeviceModes else { return false }
    guard modes.audience(for: .base) != .off else { return false }
    return modes.audience(for: category) == .contacts
  }

  func isGranted(for category: TelemetryCategory) -> Bool {
    (displayedFlags & category.flag.rawValue) != 0
  }

  func statusText(for category: TelemetryCategory) -> String {
    guard let modes = matchingDeviceModes else {
      return L10n.Settings.Telemetry.Sharing.unavailable
    }
    let baseAudience = modes.audience(for: .base)
    guard baseAudience != .off else {
      return TelemetryAudience.off.localizedTitle
    }
    let audience = modes.audience(for: category)
    if baseAudience == .contacts, category != .base, audience == .everyone {
      return isGranted(for: .base)
        ? L10n.Settings.Telemetry.Sharing.included
        : L10n.Settings.Telemetry.Sharing.requiresBattery
    }
    return audience.localizedTitle
  }

  func reload() async {
    guard !isSaving else { return }
    let generation = activeGeneration
    do {
      let fetched = try await fetchContact()
      guard isActive, activeGeneration == generation, !isSaving else { return }
      contact = fetched
      displayedFlags = fetched?.flags ?? 0
    } catch {}
  }

  func setCategory(_ category: TelemetryCategory, granted: Bool) {
    guard !isSaving,
          connectionState == .ready,
          let modes = matchingDeviceModes,
          modes.audience(for: .base) != .off,
          modes.audience(for: category) == .contacts else { return }

    let previousFlags = displayedFlags
    let nextFlags = TelemetryShareEdit.flags(
      applying: category,
      granted: granted,
      modes: modes,
      to: previousFlags
    )
    guard nextFlags != previousFlags else { return }

    let generation = activeGeneration
    let editID = UUID()
    latestEditID = editID
    displayedFlags = nextFlags
    isSaving = true
    errorMessage = nil

    let telemetryBits = ContactFlags(rawValue: nextFlags).intersection(.telemetryAll)
    Task { [weak self] in
      guard let self else { return }
      do {
        let updated = try await writePermissions(telemetryBits: telemetryBits)
        guard isActive, activeGeneration == generation, latestEditID == editID else { return }
        contact = updated
        displayedFlags = updated.flags
        isSaving = false
      } catch {
        guard isActive, activeGeneration == generation, latestEditID == editID else { return }
        displayedFlags = previousFlags
        isSaving = false
        errorMessage = error.userFacingMessage
      }
    }
  }

  private func fetchContact() async throws -> ContactDTO? {
    #if DEBUG
      if let fetchContactForTesting {
        return try await fetchContactForTesting(contactID)
      }
    #endif
    return try await dataStore?.fetchContact(id: contactID)
  }

  private func writePermissions(telemetryBits: ContactFlags) async throws -> ContactDTO {
    #if DEBUG
      if let setPermissionsForTesting {
        return try await setPermissionsForTesting(contactID, telemetryBits)
      }
    #endif
    guard let contactService else {
      throw ConnectionError.notConnected
    }
    return try await contactService.setTelemetryPermissions(contactID, telemetryBits: telemetryBits)
  }
}
