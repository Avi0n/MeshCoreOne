import Foundation
import MC1Services

@Observable
@MainActor
final class TelemetrySettingsState {
  struct LocationEveryoneConfirmation: Equatable, Sendable {
    let id: UUID
    let generation: Int
    let radioID: UUID
    let baseAudience: TelemetryAudience
  }

  var contacts: [ContactDTO] = []
  var searchText = ""
  var showFavoritesOnly = false
  var isSaving = false
  var errorMessage: String?
  var retryAlert = RetryAlertState()
  var pendingLocationEveryoneConfirmation: LocationEveryoneConfirmation?

  private(set) var isActive = false
  private(set) var activeGeneration = 0
  @ObservationIgnored private var armedLocationEveryoneConfirmationID: UUID?

  @ObservationIgnored private var settingsServiceProvider: @MainActor () -> SettingsService? = { nil }
  @ObservationIgnored private var contactServiceProvider: @MainActor () -> ContactService? = { nil }
  private var connectedDeviceProvider: @MainActor () -> DeviceDTO? = { nil }
  private var connectionStateProvider: @MainActor () -> DeviceConnectionState = { .disconnected }

  #if DEBUG
    @ObservationIgnored var writeModeForTesting: (@MainActor (TelemetryCategory, UInt8) async throws -> Void)?
    @ObservationIgnored var fetchContactsForTesting: (@MainActor (UUID) async throws -> [ContactDTO])?
    @ObservationIgnored var setPermissionsForTesting: (@MainActor (UUID, ContactFlags) async throws -> ContactDTO)?
  #endif

  var settingsService: SettingsService? {
    settingsServiceProvider()
  }

  var contactService: ContactService? {
    contactServiceProvider()
  }

  var connectedDevice: DeviceDTO? {
    connectedDeviceProvider()
  }

  var connectionState: DeviceConnectionState {
    connectionStateProvider()
  }

  var displayedModes: TelemetryModes {
    connectedDevice?.telemetryModes ?? TelemetryModes()
  }

  var showsContactsSection: Bool {
    guard connectedDevice != nil, audience(for: .base) != .off else { return false }
    return TelemetryCategory.allCases.contains { audience(for: $0) == .contacts }
  }

  var filteredContacts: [ContactDTO] {
    var result = contacts
    if showFavoritesOnly {
      result = result.filter(\.isFavorite)
    }
    if !searchText.isEmpty {
      result = result.filter { $0.displayName.localizedStandardContains(searchText) }
    }
    return result.sorted { lhs, rhs in
      if lhs.isFavorite != rhs.isFavorite {
        return lhs.isFavorite && !rhs.isFavorite
      }
      let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
      if order != .orderedSame {
        return order == .orderedAscending
      }
      return lhs.id.uuidString < rhs.id.uuidString
    }
  }

  func configure(
    settingsService: @escaping @MainActor () -> SettingsService?,
    contactService: @escaping @MainActor () -> ContactService?,
    connectedDevice: @escaping @MainActor () -> DeviceDTO?,
    connectionState: @escaping @MainActor () -> DeviceConnectionState
  ) {
    settingsServiceProvider = settingsService
    contactServiceProvider = contactService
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
    armedLocationEveryoneConfirmationID = nil
    pendingLocationEveryoneConfirmation = nil
  }

  func audience(for category: TelemetryCategory) -> TelemetryAudience {
    displayedModes.audience(for: category)
  }

  func selectAudience(
    _ newAudience: TelemetryAudience,
    for category: TelemetryCategory,
    onMaxRetriesExceeded: @escaping @MainActor () -> Void = {}
  ) {
    guard !isSaving, connectionState == .ready, let device = connectedDevice else { return }
    if category != .base, audience(for: .base) == .off { return }
    guard newAudience != device.telemetryModes.audience(for: category) else { return }
    if category == .location, newAudience == .everyone {
      let confirmation = LocationEveryoneConfirmation(
        id: UUID(),
        generation: activeGeneration,
        radioID: device.radioID,
        baseAudience: device.telemetryModes.audience(for: .base)
      )
      armedLocationEveryoneConfirmationID = confirmation.id
      pendingLocationEveryoneConfirmation = confirmation
      return
    }
    armedLocationEveryoneConfirmationID = nil
    pendingLocationEveryoneConfirmation = nil
    startModeWrite(category: category, audience: newAudience, onMaxRetriesExceeded: onMaxRetriesExceeded)
  }

  func confirmLocationEveryone(
    _ confirmation: LocationEveryoneConfirmation,
    onMaxRetriesExceeded: @escaping @MainActor () -> Void = {}
  ) {
    guard armedLocationEveryoneConfirmationID == confirmation.id else { return }
    armedLocationEveryoneConfirmationID = nil
    pendingLocationEveryoneConfirmation = nil
    guard isActive,
          activeGeneration == confirmation.generation,
          !isSaving,
          connectionState == .ready,
          connectedDevice?.radioID == confirmation.radioID else { return }
    startModeWrite(category: .location, audience: .everyone, onMaxRetriesExceeded: onMaxRetriesExceeded)
  }

  func cancelLocationEveryone(_ confirmation: LocationEveryoneConfirmation) {
    if armedLocationEveryoneConfirmationID == confirmation.id {
      armedLocationEveryoneConfirmationID = nil
    }
    if pendingLocationEveryoneConfirmation?.id == confirmation.id {
      pendingLocationEveryoneConfirmation = nil
    }
  }

  func reloadContacts() async {
    let generation = activeGeneration
    guard let radioID = connectedDevice?.radioID else {
      if isActive, activeGeneration == generation {
        contacts = []
      }
      return
    }
    do {
      let loaded = try await fetchChatContacts(radioID: radioID)
      guard isActive, activeGeneration == generation, connectedDevice?.radioID == radioID else { return }
      contacts = loaded
    } catch {}
  }

  private func startModeWrite(
    category: TelemetryCategory,
    audience: TelemetryAudience,
    onMaxRetriesExceeded: @escaping @MainActor () -> Void
  ) {
    guard let device = connectedDevice else { return }
    let generation = activeGeneration
    let capturedRadioID = device.radioID
    let preWriteModes = device.telemetryModes
    let targetModes = preWriteModes.updating(category, to: audience)

    isSaving = true
    errorMessage = nil

    Task { [weak self] in
      guard let self else { return }
      do {
        try await writeMode(category: category, value: audience.rawValue)
      } catch let error as SettingsServiceError where error.isRetryable {
        if isActive, activeGeneration == generation {
          isSaving = false
          retryAlert.show(
            message: error.userFacingMessage,
            onRetry: { [weak self] in
              self?.startModeWrite(
                category: category,
                audience: audience,
                onMaxRetriesExceeded: onMaxRetriesExceeded
              )
            },
            onMaxRetriesExceeded: onMaxRetriesExceeded
          )
        }
        return
      } catch {
        if isActive, activeGeneration == generation {
          isSaving = false
          errorMessage = error.userFacingMessage
        }
        return
      }

      if isActive, activeGeneration == generation {
        retryAlert.reset()
      }

      await runRepairIfNeeded(
        generation: generation,
        capturedRadioID: capturedRadioID,
        preWriteModes: preWriteModes,
        targetModes: targetModes
      )
    }
  }

  private func runRepairIfNeeded(
    generation: Int,
    capturedRadioID: UUID,
    preWriteModes: TelemetryModes,
    targetModes: TelemetryModes
  ) async {
    guard targetModes.audience(for: .base) == .contacts else {
      if isActive, activeGeneration == generation {
        isSaving = false
      }
      return
    }

    var observedTargetModes = false
    func canContinueRepair() -> Bool {
      guard isActive,
            activeGeneration == generation,
            connectionState == .ready,
            let liveDevice = connectedDevice,
            liveDevice.radioID == capturedRadioID else {
        return false
      }
      let currentModes = liveDevice.telemetryModes
      if currentModes == targetModes {
        observedTargetModes = true
        return true
      }
      return !observedTargetModes && currentModes == preWriteModes
    }

    guard canContinueRepair() else {
      if isActive, activeGeneration == generation {
        isSaving = false
      }
      return
    }

    do {
      let chatContacts = try await fetchChatContacts(radioID: capturedRadioID)
      let candidates = chatContacts
        .filter { TelemetryShareEdit.needsBaseGrant(flags: $0.flags, modes: targetModes) }
        .sorted { $0.id.uuidString < $1.id.uuidString }

      for contact in candidates {
        guard canContinueRepair() else {
          if isActive, activeGeneration == generation {
            isSaving = false
          }
          return
        }
        let bits = ContactFlags(rawValue: contact.flags | ContactFlags.telemetryBase.rawValue)
          .intersection(.telemetryAll)
        let updated = try await setPermissions(contactID: contact.id, telemetryBits: bits)
        if isActive, activeGeneration == generation, let index = contacts.firstIndex(where: { $0.id == updated.id }) {
          contacts[index] = updated
        }
      }

      if isActive, activeGeneration == generation {
        isSaving = false
        if let refreshed = try? await fetchChatContacts(radioID: capturedRadioID),
           isActive, activeGeneration == generation {
          contacts = refreshed
        }
      }
    } catch {
      if isActive, activeGeneration == generation {
        errorMessage = error.userFacingMessage
        isSaving = false
      }
    }
  }

  private func writeMode(category: TelemetryCategory, value: UInt8) async throws {
    #if DEBUG
      if let writeModeForTesting {
        try await writeModeForTesting(category, value)
        return
      }
    #endif
    guard let settingsService else {
      throw ConnectionError.notConnected
    }
    try await settingsService.setOtherParamsVerified(
      telemetryModeBase: category == .base ? value : nil,
      telemetryModeLocation: category == .location ? value : nil,
      telemetryModeEnvironment: category == .environment ? value : nil
    )
  }

  private func fetchChatContacts(radioID: UUID) async throws -> [ContactDTO] {
    #if DEBUG
      if let fetchContactsForTesting {
        return try await fetchContactsForTesting(radioID).filter { $0.type == .chat }
      }
    #endif
    guard let contactService else { return [] }
    return try await contactService.getContacts(radioID: radioID).filter { $0.type == .chat }
  }

  private func setPermissions(contactID: UUID, telemetryBits: ContactFlags) async throws -> ContactDTO {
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
