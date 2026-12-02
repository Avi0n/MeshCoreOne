import Foundation
import MeshCore
import OSLog

// MARK: - Node Config Service Errors

/// Identifies which radio parameter failed range validation. Kept `L10n`-free so the service
/// layer carries no localization; the app layer maps each case to a localized field label.
public enum RadioField: Sendable, Equatable {
  case frequency, bandwidth, spreadingFactor, codingRate, txPower
}

/// Identifies which coordinate failed range validation, and on which record. Kept `L10n`-free
/// so the service layer carries no localization; the app layer maps each case to a localized label.
public enum CoordinateField: Sendable, Equatable {
  case positionLatitude, positionLongitude
  case contactLatitude(name: String), contactLongitude(name: String)
}

public enum NodeConfigServiceError: Error, LocalizedError, Sendable {
  case invalidChannelSecret(index: Int, hexLength: Int)
  case invalidContactPublicKey(name: String)
  case invalidPathHashMode(name: String, mode: UInt8)
  case invalidPrivateKey(hexLength: Int)
  case invalidRadioSettings(field: RadioField)
  case noAvailableChannelSlot(name: String)
  case invalidCoordinate(field: CoordinateField)
  case invalidOutPath(name: String)
  case contactCapacityExceeded(needed: Int, available: Int)

  public var errorDescription: String? {
    switch self {
    case let .invalidChannelSecret(index, hexLength):
      "Channel \(index) has invalid secret (\(hexLength) hex chars, expected 32)"
    case let .invalidContactPublicKey(name):
      "Contact \"\(name)\" has an invalid public key"
    case let .invalidPathHashMode(name, mode):
      "Contact \"\(name)\" has unsupported path hash mode \(mode) (expected 0, 1, or 2)"
    case let .invalidPrivateKey(hexLength):
      "Invalid private key (\(hexLength) hex chars, expected \(ProtocolLimits.privateKeySize * 2))"
    case .invalidRadioSettings:
      "Radio parameter is outside the supported range"
    case let .noAvailableChannelSlot(name):
      "No empty channel slot available for \"\(name)\""
    case .invalidCoordinate:
      "Coordinate is invalid or out of range"
    case let .invalidOutPath(name):
      "Contact \"\(name)\" has an invalid routing path"
    case let .contactCapacityExceeded(needed, available):
      "Import needs \(needed) free contact slot(s) but only \(available) remain on the device"
    }
  }
}

// MARK: - Import Progress

/// Identifies which destructive write an ``ImportProgress`` update precedes. Kept `L10n`-free
/// so the service layer carries no localization; the app layer maps each case to a localized
/// description for display.
public enum ImportStep: Sendable, Equatable {
  case position, otherParameters, privateKey, nodeName
  case radioParameters, txPower
  case channel(name: String)
  case contact(name: String)
}

/// Reports import progress to the UI.
public struct ImportProgress: Sendable {
  public let step: ImportStep
  public let current: Int
  public let total: Int
}

// MARK: - Import Preview

/// A non-destructive summary of what an import would do, used to drive the confirmation UI
/// before any write. Computed by running the same planner the import uses.
public struct ImportPreview: Sendable {
  /// True when at least one channel write would replace an already-configured slot whose
  /// name or secret differs — i.e. the channels section is not purely additive.
  public let channelsOverwriteExisting: Bool
}

// MARK: - Node Config Service

/// Exports device configuration to `MeshCoreNodeConfig` and imports it back,
/// handling section filtering, other-params merging, and safe import ordering.
public actor NodeConfigService {
  private var session: any MeshCoreSessionProtocol
  private var settingsService: SettingsService
  private var channelService: ChannelService
  private let dataStore: any PersistenceStoreProtocol
  private var contactRadio: (any ContactRadioOwning)?
  /// Injected by `ServiceContainer` at construction.
  private weak var syncCoordinator: SyncCoordinator?
  private let logger = Logger(subsystem: "com.mc1", category: "NodeConfigService")
  private var onIdentityImport: (@Sendable (Data) async throws -> UUID?)?
  private var importIsRunning = false
  private var publicAdmissionRetired = false
  private var importedRadioID: UUID?
  private var onImportFinished: (@Sendable () async throws -> Void)?

  public init(
    session: any MeshCoreSessionProtocol,
    settingsService: SettingsService,
    channelService: ChannelService,
    dataStore: any PersistenceStoreProtocol,
    syncCoordinator: SyncCoordinator?,
    contactRadio: (any ContactRadioOwning)? = nil
  ) {
    self.session = session
    self.settingsService = settingsService
    self.channelService = channelService
    self.dataStore = dataStore
    self.syncCoordinator = syncCoordinator
    self.contactRadio = contactRadio
  }

  func setIdentityImportHandler(_ handler: @escaping @Sendable (Data) async throws -> UUID?) {
    onIdentityImport = handler
  }

  func adoptImportRuntime(
    session: MeshCoreSession, settingsService: SettingsService,
    channelService: ChannelService, syncCoordinator: SyncCoordinator,
    contactRadio: any ContactRadioOwning, onImportFinished: @escaping @Sendable () async throws -> Void
  ) -> Bool {
    guard importIsRunning else { return false }
    self.session = session
    self.settingsService = settingsService
    self.channelService = channelService
    self.syncCoordinator = syncCoordinator
    self.contactRadio = contactRadio
    publicAdmissionRetired = true
    self.onImportFinished = onImportFinished
    return true
  }

  func retirePublicAdmission() {
    publicAdmissionRetired = true
  }

  func tryRetirePublicAdmissionForStandaloneImport() -> Bool {
    guard !importIsRunning, !publicAdmissionRetired else { return false }
    publicAdmissionRetired = true
    return true
  }

  func restorePublicAdmissionForStandaloneImport() {
    publicAdmissionRetired = false
  }

  /// Whether a sync coordinator was injected at construction.
  var hasSyncCoordinatorWired: Bool {
    syncCoordinator != nil
  }

  // MARK: - Export

  /// Reads the device state and builds a `MeshCoreNodeConfig`.
  /// - Parameter sections: Which sections to include in the export.
  /// - Returns: A populated config struct.
  public func exportConfig(sections: ConfigSections) async throws -> MeshCoreNodeConfig {
    guard !publicAdmissionRetired else { throw CancellationError() }
    let capturedSession = session
    let settings = settingsService
    let configuration = await settings.configurationSessionForRead()
    guard !publicAdmissionRetired else { throw CancellationError() }
    let selfInfo = try await settings.getSelfInfo(using: configuration)
    guard !publicAdmissionRetired else { throw CancellationError() }

    var config = MeshCoreNodeConfig()

    if sections.nodeIdentity {
      guard !publicAdmissionRetired else { throw CancellationError() }
      config.name = selfInfo.name
      config.publicKey = selfInfo.publicKey.hexString
      // Hardened firmware disables private-key export (`featureDisabled`). Emit name +
      // public key in that case rather than failing the whole export. Any other failure
      // (transient BLE timeout, device error, cancellation) propagates, so the user sees
      // the export fail and retries instead of saving an identity backup missing its key.
      do {
        let privateKey = try await settings.exportPrivateKey(using: configuration)
        config.privateKey = privateKey.hexString
      } catch SettingsServiceError.sessionError(.featureDisabled) {
        logger.warning("Private key export disabled by firmware; exporting identity without it")
      }
    }

    if sections.radioSettings {
      config.radioSettings = Self.buildRadioSettings(from: selfInfo)
    }

    if sections.positionSettings {
      config.positionSettings = MeshCoreNodeConfig.PositionSettings(
        latitude: String(selfInfo.latitude),
        longitude: String(selfInfo.longitude)
      )
    }

    if sections.otherSettings {
      config.otherSettings = Self.buildOtherSettings(from: selfInfo)
    }

    if sections.channels {
      guard !publicAdmissionRetired else { throw CancellationError() }
      let capabilities = try await settings.queryDevice(using: configuration)
      config.channels = try await exportChannels(maxChannels: UInt8(capabilities.maxChannels), using: capturedSession)
    }

    if sections.contacts {
      guard !publicAdmissionRetired else { throw CancellationError() }
      let meshContacts = try await capturedSession.getContacts(since: nil)
      let exportable = meshContacts.filter {
        !VContactIdentity.isVContact(publicKey: $0.publicKey, selfPublicKey: selfInfo.publicKey)
      }
      config.contacts = exportable.map { Self.buildContactConfig(from: $0) }
    }

    return config
  }

  // MARK: - Import

  /// Writes a `MeshCoreNodeConfig` to the device in safe order (radio last).
  ///
  /// Runs in three phases: a non-destructive **read** of device capabilities and current
  /// channels, a pure **validate/plan** pass (``planConfigImport``)
  /// that rejects a malformed config before any write, then **execute**. Because everything
  /// that can be validated is validated up front, no validation error can land after the
  /// identity has already been rotated.
  /// - Parameters:
  ///   - config: The config to import.
  ///   - sections: Which sections to actually apply.
  ///   - radioID: The connected device UUID (needed for channel writes).
  ///   - onProgress: Optional callback for UI progress updates.
  public func importConfig(
    _ config: MeshCoreNodeConfig,
    sections: ConfigSections,
    radioID: UUID,
    onProgress: (@Sendable (ImportProgress) -> Void)? = nil
  ) async throws {
    guard !publicAdmissionRetired, !importIsRunning else { throw CancellationError() }
    importIsRunning = true
    importedRadioID = nil
    defer { importIsRunning = false; importedRadioID = nil }
    // Read + validate/plan phase (non-destructive): rejects a poison/malformed config before any write.
    let plan = try await buildImportPlan(config, sections: sections)

    // Execute phase, driven through the testable `executeConfigImport` seam. The actor supplies
    // the concrete write closures; the sequencing, progress, and cancellation live in the seam.
    do {
      try await executeConfigImport(
        plan: plan, sections: sections, radioID: radioID,
        writers: makeWriters(), logger: logger, onProgress: onProgress,
        notifyContactsChanged: { [weak self] in await self?.notifyImportedContactsChanged() }
      )
    } catch {
      try? await finishImportRuntime()
      throw error
    }
    try await finishImportRuntime()
  }

  private func finishImportRuntime() async throws {
    let completion = onImportFinished
    onImportFinished = nil
    try await completion?()
  }

  /// Resolves the admitted importer's current runtime at each selected stage.
  private func makeWriters() -> ConfigImportWriters {
    ConfigImportWriters(
      getSelfInfo: { [self] in try await settingsService.getSelfInfo() },
      importPrivateKey: { [self] key in try await importConfigPrivateKey(key) },
      setNodeName: { [self] in try await settingsService.setNodeName($0) },
      setLocation: { [self] in try await settingsService.setLocation(latitude: $0, longitude: $1) },
      setOtherParams: { [self] in try await importOtherParams($0) },
      resolveEffectiveRadioID: { [self] original, didImport in
        if didImport, let resolved = await importedRadioID { return resolved }
        return original
      },
      setRadioParams: { [self] radio in
        try await settingsService.applyImportedRadioParams(radio)
      },
      setTxPower: { [self] in try await settingsService.setTxPower($0) },
      setChannel: { [self] radioID, write in
        try await importConfigChannel(radioID: radioID, write: write)
      },
      addContact: { [self] radioID, contact in
        try await importConfigContact(radioID: radioID, contact: contact)
      }
    )
  }

  private func importConfigPrivateKey(_ key: Data) async throws {
    if let onIdentityImport {
      importedRadioID = try await onIdentityImport(key)
    } else {
      try await settingsService.importPrivateKey(key)
    }
  }

  private func importConfigChannel(radioID: UUID, write: ConfigImportPlan.ChannelWrite) async throws {
    try await channelService.setChannelWithSecret(
      radioID: radioID, index: write.index, name: write.name, secret: write.secret
    )
  }

  private func importConfigContact(radioID: UUID, contact: MeshContact) async throws {
    if let contactRadio {
      try await contactRadio.importRadioContact(radioID: radioID, contact: contact)
      return
    }
    try await session.addContact(contact)
    do {
      _ = try await dataStore.saveContact(radioID: radioID, from: contact.toContactFrame())
    } catch {
      logger.error("Contact added to device but local save failed; next sync will reconcile: \(error.localizedDescription)")
    }
  }

  private func notifyImportedContactsChanged() async {
    await syncCoordinator?.notifyContactsChanged()
  }

  /// Total destructive steps for progress reporting, derived entirely from the resolved plan so the
  /// bar reflects post-dedup channel/contact counts and validated sections rather than raw config.
  ///
  /// This must mirror the write gates in `importConfig`: every conditional `progress(...)` call
  /// there needs a matching term here, or the progress bar will under- or over-count. Keep the
  /// two in sync when adding or removing a write step. Internal (not private) so it is unit-testable.
  static func stepCount(for plan: ConfigImportPlan) -> Int {
    var count = 0
    if plan.importPrivateKey != nil { count += 1 }
    if plan.nodeName != nil { count += 1 }
    if plan.position != nil { count += 1 }
    if plan.otherSettings != nil { count += 1 }
    count += plan.channelWrites.count
    count += plan.contactRecords.count
    if plan.radioSettings != nil { count += 2 } // radio params + tx power
    return count
  }

  /// Non-destructively summarizes what an import would do, so the confirmation UI can warn
  /// about channel overwrites before any write. Runs the same planner as `importConfig`, so it
  /// also surfaces validation errors early. The selection UI shows raw per-section counts; the
  /// planner's post-dedup counts are not surfaced here, only the overwrite flag.
  public func previewImport(
    _ config: MeshCoreNodeConfig,
    sections: ConfigSections
  ) async throws -> ImportPreview {
    let plan = try await buildImportPlan(config, sections: sections)
    return ImportPreview(channelsOverwriteExisting: plan.channelsOverwriteExisting)
  }

  // MARK: - Internal Helpers

  /// Read phase shared by `importConfig` and `previewImport`: gathers device capabilities and current
  /// state (channel slots, existing contact keys, max TX power) needed to validate the config, then
  /// runs the pure planner. Non-destructive. `importConfig` re-runs this at execute time for TOCTOU
  /// freshness, so the device reads happen twice across a preview-then-apply cycle; that is an
  /// accepted cost on this cold, user-initiated path.
  private func buildImportPlan(
    _ config: MeshCoreNodeConfig,
    sections: ConfigSections
  ) async throws -> ConfigImportPlan {
    guard !publicAdmissionRetired else { throw CancellationError() }
    let capturedSession = session
    let settings = settingsService
    let configuration = await settings.configurationSessionForRead()
    guard !publicAdmissionRetired else { throw CancellationError() }
    let capabilities = try await settings.queryDevice(using: configuration)
    guard !publicAdmissionRetired else { throw CancellationError() }
    let maxChannels = UInt8(capabilities.maxChannels)
    let maxContacts = Int(capabilities.maxContacts)

    let existingChannels = sections.channels
      ? try await readExistingChannels(maxChannels: maxChannels, using: capturedSession)
      : []
    guard !publicAdmissionRetired else { throw CancellationError() }

    // Full records let the planner skip a contact the device already stores unchanged.
    // The V-contact uses no slot. Omit the live key and the file public key's V-contact;
    // contact writes run after the private key changes identity.
    var existingContacts: [String: MeshContact] = try await sections.contacts
      ? Dictionary(
        capturedSession.getContacts(since: nil).map { ($0.publicKey.hexString, $0) },
        uniquingKeysWith: { _, latest in latest }
      )
      : [:]
    guard !publicAdmissionRetired else { throw CancellationError() }

    // Self-info is shared by V-contact capacity filtering and max TX power.
    let selfInfo = (sections.contacts || sections.radioSettings)
      ? try await settings.getSelfInfo(using: configuration)
      : nil
    guard !publicAdmissionRetired else { throw CancellationError() }

    var planConfig = config
    if sections.contacts {
      var selfKeys: [Data] = []
      if let selfPublicKey = selfInfo?.publicKey {
        selfKeys.append(selfPublicKey)
        if let vKey = VContactIdentity.publicKey(forSelfPublicKey: selfPublicKey) {
          existingContacts.removeValue(forKey: vKey.hexString)
        }
      }
      if let publicKeyHex = planConfig.publicKey,
         let fileKey = Data(hexString: publicKeyHex),
         fileKey.count == ProtocolLimits.publicKeySize {
        selfKeys.append(fileKey)
      }
      if let contacts = planConfig.contacts {
        planConfig.contacts = contacts.filter {
          !VContactIdentity.isVContact(publicKeyHex: $0.publicKey, selfPublicKeys: selfKeys)
        }
      }
    }

    // The txPower upper bound is hardware/build-specific, so read the device's max rather than
    // assuming a fixed maximum. Only needed when the radio section is selected.
    let maxTxPower = sections.radioSettings
      ? (selfInfo?.maxTxPower ?? 0)
      : 0

    return try planConfigImport(
      config: planConfig,
      sections: sections,
      maxChannels: maxChannels,
      maxContacts: maxContacts,
      maxTxPower: maxTxPower,
      existingChannels: existingChannels,
      existingContacts: existingContacts
    )
  }

  /// Reads every channel slot from the device and classifies it as configured or empty.
  private func readExistingChannels(
    maxChannels: UInt8, using capturedSession: any MeshCoreSessionProtocol
  ) async throws -> [DeviceChannelSlot] {
    var slots: [DeviceChannelSlot] = []
    for index in 0 as UInt8..<maxChannels {
      try Task.checkCancellation()
      guard !publicAdmissionRetired else { throw CancellationError() }
      let info = try await capturedSession.getChannel(index: index)
      slots.append(DeviceChannelSlot(
        index: index,
        name: info.name,
        secret: info.secret,
        isConfigured: ChannelService.isChannelConfigured(name: info.name, secret: info.secret)
      ))
    }
    return slots
  }

  /// Reads all configured channels from the device.
  private func exportChannels(
    maxChannels: UInt8, using capturedSession: any MeshCoreSessionProtocol
  ) async throws -> [MeshCoreNodeConfig.ChannelConfig] {
    var channels: [MeshCoreNodeConfig.ChannelConfig] = []
    for index in 0..<maxChannels {
      guard !publicAdmissionRetired else { throw CancellationError() }
      let info = try await capturedSession.getChannel(index: index)
      guard ChannelService.isChannelConfigured(name: info.name, secret: info.secret) else {
        continue
      }
      channels.append(MeshCoreNodeConfig.ChannelConfig(
        name: info.name,
        secret: info.secret.hexString
      ))
    }
    return channels
  }

  /// Sends only the other-settings fields present in the import.
  /// `advertisementType` is neither exported nor imported here (firmware-managed).
  func importOtherParams(_ imported: MeshCoreNodeConfig.OtherSettings) async throws {
    // Named fields are merged inside the session serializer, so a missing key is not filled from a snapshot taken before admission.
    try await settingsService.setOtherParamsVerified(
      autoAddContacts: imported.manualAddContacts.map { $0 == 0 },
      telemetryModeBase: imported.telemetryModeBase,
      telemetryModeLocation: imported.telemetryModeLocation,
      telemetryModeEnvironment: imported.telemetryModeEnvironment,
      advertLocationPolicyRaw: imported.advertLocationPolicy,
      multiAcks: imported.multiAcks
    )
  }
}

// MARK: - Execute Orchestration (testable seam)

/// The concrete device/database write operations `executeConfigImport` performs, one per closure.
/// `NodeConfigService` builds these from its services; tests build spies, so the destructive-path
/// sequencing can be exercised without a live `MeshCoreSession`.
struct ConfigImportWriters {
  /// Reads device state for the name, position, and TX diff gates.
  /// Radio comparison happens when `setRadioParams` runs, under the RF owner.
  let getSelfInfo: @Sendable () async throws -> SelfInfo
  let importPrivateKey: @Sendable (Data) async throws -> Void
  let setNodeName: @Sendable (String) async throws -> Void
  let setLocation: @Sendable (_ latitude: Double, _ longitude: Double) async throws -> Void
  let setOtherParams: @Sendable (MeshCoreNodeConfig.OtherSettings) async throws -> Void
  let resolveEffectiveRadioID: @Sendable (_ original: UUID, _ didImportPrivateKey: Bool) async throws -> UUID
  let setRadioParams: @Sendable (MeshCoreNodeConfig.RadioSettings) async throws -> Void
  let setTxPower: @Sendable (Int8) async throws -> Void
  let setChannel: @Sendable (_ radioID: UUID, _ write: ConfigImportPlan.ChannelWrite) async throws -> Void
  let addContact: @Sendable (_ radioID: UUID, _ contact: MeshContact) async throws -> Void
}

// MARK: - Pref/radio diff gates (testable seam)

/// Name, position, and TX use the import's initial observation.
/// RF comparison runs after admission to its operation owner.
func nodeNameNeedsWrite(_ name: String, current: SelfInfo) -> Bool {
  // Compare the truncated name the device actually stores: setNodeName truncates to the firmware
  // field width before writing, so a longer name whose stored bytes already match must not re-commit.
  name.utf8Prefix(maxBytes: ProtocolLimits.maxUsableNameBytes) != current.name
}

func locationNeedsWrite(_ position: ConfigImportPlan.Coordinate, current: SelfInfo) -> Bool {
  // Compare the integer the device persists, not raw doubles, so two coordinates that encode
  // identically are treated as equal.
  PacketBuilder.scaledCoordinate(position.latitude, in: PacketBuilder.latitudeRange)
    != PacketBuilder.scaledCoordinate(current.latitude, in: PacketBuilder.latitudeRange)
    || PacketBuilder.scaledCoordinate(position.longitude, in: PacketBuilder.longitudeRange)
    != PacketBuilder.scaledCoordinate(current.longitude, in: PacketBuilder.longitudeRange)
}

func radioParamsNeedWrite(_ radio: MeshCoreNodeConfig.RadioSettings, current: SelfInfo) -> Bool {
  // Compare through the same MHz/kHz scaling the export used, so a re-import of an unchanged
  // radio matches. TX power is gated separately (it can legitimately differ alone), so normalize
  // it out and let the struct's Equatable cover every other field as the type evolves.
  var expected = NodeConfigService.buildRadioSettings(from: current)
  expected.txPower = radio.txPower
  return radio != expected
}

func txPowerNeedsWrite(_ radio: MeshCoreNodeConfig.RadioSettings, current: SelfInfo) -> Bool {
  radio.txPower != current.txPower
}

/// Applies identity before partition-scoped writes and radio settings last to preserve connectivity.
/// Progress follows acknowledged writes; the identity owner separately reports an unknown wire outcome.
func executeConfigImport(
  plan: ConfigImportPlan,
  sections: ConfigSections,
  radioID: UUID,
  writers: ConfigImportWriters,
  logger: Logger,
  onProgress: (@Sendable (ImportProgress) -> Void)?,
  notifyContactsChanged: @Sendable () async -> Void = {}
) async throws {
  let totalSteps = NodeConfigService.stepCount(for: plan)
  var currentStep = 0
  func progress(_ step: ImportStep) {
    currentStep += 1
    onProgress?(ImportProgress(step: step, current: currentStep, total: totalSteps))
  }
  func checkCancellation() throws {
    guard !Task.isCancelled else { throw CancellationError() }
  }

  // Name, position, and TX compare against this read. Radio compares again after the RF owner
  // admits this import, so a newer RF write is not skipped from the earlier snapshot.
  let needsPrefState = plan.nodeName != nil || plan.position != nil || plan.radioSettings != nil
  let prefState = needsPrefState ? try await writers.getSelfInfo() : nil

  var effectiveRadioID = radioID
  if let privateKey = plan.importPrivateKey {
    try checkCancellation()
    do {
      try await writers.importPrivateKey(privateKey)
    } catch let failure as ConfigIdentityImportFailure {
      progress(.privateKey)
      throw failure.underlying
    }
    progress(.privateKey)
    logger.info("Imported private key")
  }
  if let name = plan.nodeName {
    try checkCancellation()
    if prefState.map({ nodeNameNeedsWrite(name, current: $0) }) ?? true {
      try await writers.setNodeName(name)
      logger.info("Set node name: \(name)")
    } else {
      logger.info("Skipped node name (already \(name))")
    }
    progress(.nodeName)
  }
  if sections.nodeIdentity {
    effectiveRadioID = try await writers.resolveEffectiveRadioID(radioID, plan.importPrivateKey != nil)
    if effectiveRadioID != radioID {
      logger.info("Post-identity reconciliation reassigned radioID to \(effectiveRadioID)")
    }
  }

  if let position = plan.position {
    try checkCancellation()
    if prefState.map({ locationNeedsWrite(position, current: $0) }) ?? true {
      try await writers.setLocation(position.latitude, position.longitude)
      logger.info("Set position: \(position.latitude), \(position.longitude)")
    } else {
      logger.info("Skipped position (unchanged)")
    }
    progress(.position)
  }

  if let other = plan.otherSettings {
    try checkCancellation()
    try await writers.setOtherParams(other)
    progress(.otherParameters)
    logger.info("Set other params")
  }

  for write in plan.channelWrites {
    try checkCancellation()
    try await writers.setChannel(effectiveRadioID, write)
    progress(.channel(name: write.name))
    logger.info("Set channel \(write.index): \(write.name)")
  }

  for contact in plan.contactRecords {
    try checkCancellation()
    try await writers.addContact(effectiveRadioID, contact)
    // writers.addContact only throws if the device add failed; a local-save failure is
    // logged and swallowed there, so reaching this line means the contact is on the
    // device and the progress yield must fire.
    progress(.contact(name: contact.advertisedName))
    logger.info("Imported contact: \(contact.advertisedName)")
  }
  if sections.contacts {
    // Refresh contacts as soon as they are written, before the radio step, so a later radio
    // failure does not suppress the UI update for contacts that already landed.
    await notifyContactsChanged()
  }

  // Radio goes last (minimizes mesh isolation on BLE disconnect). The RF writer owns the
  // compare. TX power stays a separate step, gated on the earlier read.
  if let radio = plan.radioSettings {
    try checkCancellation()
    try await writers.setRadioParams(radio)
    progress(.radioParameters)

    try checkCancellation()
    if prefState.map({ txPowerNeedsWrite(radio, current: $0) }) ?? true {
      do {
        try await writers.setTxPower(radio.txPower)
      } catch {
        // Params already retuned the node; flag that power did not follow so the failure
        // isn't mistaken for "radio unchanged."
        logger.error("Radio step finished but TX power did not: \(error.localizedDescription)")
        throw error
      }
      logger.info("Set TX power: \(radio.txPower)")
    } else {
      logger.info("Skipped TX power (already \(radio.txPower))")
    }
    progress(.txPower)
  }
}

// MARK: - Static Builders (testable without actor)

public extension NodeConfigService {
  /// Builds radio settings from SelfInfo.
  static func buildRadioSettings(from info: SelfInfo) -> MeshCoreNodeConfig.RadioSettings {
    MeshCoreNodeConfig.RadioSettings(
      frequency: UInt32((info.radioFrequency * 1000).rounded()),
      bandwidth: UInt32((info.radioBandwidth * 1000).rounded()),
      spreadingFactor: info.radioSpreadingFactor,
      codingRate: info.radioCodingRate,
      txPower: info.txPower
    )
  }

  /// Builds other settings from SelfInfo, matching official companion app format.
  static func buildOtherSettings(from info: SelfInfo) -> MeshCoreNodeConfig.OtherSettings {
    MeshCoreNodeConfig.OtherSettings(
      manualAddContacts: info.manualAddContacts ? 1 : 0,
      advertLocationPolicy: info.advertisementLocationPolicy
    )
  }

  /// Builds a contact config from a MeshContact.
  internal static func buildContactConfig(from contact: MeshContact) -> MeshCoreNodeConfig.ContactConfig {
    let outPath: String? = if contact.isFloodPath {
      nil
    } else if contact.pathByteLength > 0, !contact.outPath.isEmpty {
      contact.outPath.prefix(contact.pathByteLength).hexString
    } else {
      ""
    }

    // Extract hash mode from encoded outPathLength (upper 2 bits)
    let pathHashMode: UInt8? = contact.isFloodPath ? nil : contact.outPathLength >> 6

    return MeshCoreNodeConfig.ContactConfig(
      type: contact.typeRawValue,
      name: contact.advertisedName,
      publicKey: contact.publicKey.hexString,
      flags: contact.flags.rawValue,
      latitude: String(contact.latitude),
      longitude: String(contact.longitude),
      lastAdvert: UInt32(contact.lastAdvertisement.timeIntervalSince1970),
      lastModified: UInt32(contact.lastModified.timeIntervalSince1970),
      outPath: outPath,
      pathHashMode: pathHashMode
    )
  }
}
