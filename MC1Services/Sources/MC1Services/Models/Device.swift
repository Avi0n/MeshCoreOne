import CoreLocation
import Foundation
import MeshCore
import SwiftData

/// Represents a connected MeshCore BLE device.
/// Each device has its own isolated data store for contacts, messages, and channels.
@Model
public final class Device {
  /// Live-connection handle. Equals the Bluetooth peripheral UUID when the row has one.
  /// A transport switch keeps it. A WiFi-only row keeps the id it was first saved under.
  @Attribute(.unique)
  public var id: UUID

  /// New column (not renamed from deviceID), so no @Attribute(originalName:) unlike child models.
  public var radioID: UUID = UUID()

  /// The 32-byte public key of the device
  public var publicKey: Data

  /// Human-readable name of the node
  public var nodeName: String

  /// Firmware version code (e.g., 8)
  public var firmwareVersion: UInt8

  /// Firmware version string (e.g., "v1.11.0")
  public var firmwareVersionString: String

  /// Manufacturer name
  public var manufacturerName: String

  /// Build date string
  public var buildDate: String

  /// Maximum number of contacts supported
  public var maxContacts: UInt16

  /// Maximum number of channels supported
  public var maxChannels: UInt8

  /// Radio frequency in kHz
  public var frequency: UInt32

  /// Radio bandwidth in kHz
  public var bandwidth: UInt32

  /// LoRa spreading factor (5-12)
  public var spreadingFactor: UInt8

  /// LoRa coding rate (5-8)
  public var codingRate: UInt8

  /// Transmit power in dBm (may be negative)
  public var txPower: Int8

  /// Maximum transmit power in dBm
  public var maxTxPower: Int8

  /// Node latitude (scaled by 1e6)
  public var latitude: Double

  /// Node longitude (scaled by 1e6)
  public var longitude: Double

  /// BLE PIN (0 = disabled, 100000-999999 = enabled)
  public var blePin: UInt32

  /// Whether client repeat mode is enabled (v9+ firmware)
  public var clientRepeat: Bool = false

  /// Path hash mode (0=1-byte, 1=2-byte, 2=3-byte hashes). Firmware v10+.
  public var pathHashMode: UInt8 = 0

  /// Name of the device's persisted default flood scope, or `nil` when cleared. Firmware v11+.
  /// The scope key is derived from this name on-demand via ``MeshCore/FloodScope/region(_:)``;
  /// only the name is cached here because the user-facing flow selects regions by name.
  public var defaultFloodScopeName: String?

  /// Cached radio settings from before repeat mode was enabled, for restoration on disable.
  /// All 4 fields are set together when enabling repeat mode, and cleared together when disabling.
  public var preRepeatFrequency: UInt32?
  public var preRepeatBandwidth: UInt32?
  public var preRepeatSpreadingFactor: UInt8?
  public var preRepeatCodingRate: UInt8?

  /// Manual add contacts mode
  public var manualAddContacts: Bool

  /// Auto-add configuration bitmask from device
  public var autoAddConfig: UInt8 = 0

  /// Maximum hops for auto-add filtering. 0 = no limit, 1 = direct only, N = up to N-1 hops.
  public var autoAddMaxHops: UInt8 = 0

  /// Number of acknowledgments to send for direct messages (0=disabled, 1-2 typical)
  public var multiAcks: UInt8

  /// Telemetry mode for base data
  public var telemetryModeBase: UInt8

  /// Telemetry mode for location data
  public var telemetryModeLoc: UInt8

  /// Telemetry mode for environment data
  public var telemetryModeEnv: UInt8

  /// Advertisement location policy
  public var advertLocationPolicy: UInt8

  /// Last time the device was connected
  public var lastConnected: Date

  /// Last sync timestamp for contacts (watermark for incremental sync)
  public var lastContactSync: UInt32

  /// Whether this is the currently active device
  public var isActive: Bool

  /// Selected OCV preset name (nil = liIon default)
  public var ocvPreset: String?

  /// Last catalog name the user applied. Live RF can match more than one name, so the radio tuple is not identity.
  public var appliedRadioPresetID: String?

  /// Custom OCV array as comma-separated string (e.g., "4240,4112,4029,...")
  public var customOCVArrayString: String?

  /// Connection methods available for this device (BLE, WiFi, etc.)
  public var connectionMethods: [ConnectionMethod] = []

  /// Region codes known to this device
  public var knownRegions: [String] = []

  public init(
    id: UUID = UUID(),
    radioID: UUID = UUID(),
    publicKey: Data,
    nodeName: String,
    firmwareVersion: UInt8 = 0,
    firmwareVersionString: String = "",
    manufacturerName: String = "",
    buildDate: String = "",
    maxContacts: UInt16 = 100,
    maxChannels: UInt8 = 8,
    frequency: UInt32 = Device.Defaults.frequency,
    bandwidth: UInt32 = Device.Defaults.bandwidth,
    spreadingFactor: UInt8 = Device.Defaults.spreadingFactor,
    codingRate: UInt8 = Device.Defaults.codingRate,
    txPower: Int8 = Device.Defaults.txPower,
    maxTxPower: Int8 = Device.Defaults.maxTxPower,
    latitude: Double = Device.Defaults.latitude,
    longitude: Double = Device.Defaults.longitude,
    blePin: UInt32 = Device.Defaults.blePin,
    clientRepeat: Bool = Device.Defaults.clientRepeat,
    pathHashMode: UInt8 = Device.Defaults.pathHashMode,
    defaultFloodScopeName: String? = Device.Defaults.defaultFloodScopeName,
    preRepeatFrequency: UInt32? = Device.Defaults.preRepeatFrequency,
    preRepeatBandwidth: UInt32? = Device.Defaults.preRepeatBandwidth,
    preRepeatSpreadingFactor: UInt8? = Device.Defaults.preRepeatSpreadingFactor,
    preRepeatCodingRate: UInt8? = Device.Defaults.preRepeatCodingRate,
    manualAddContacts: Bool = Device.Defaults.manualAddContacts,
    autoAddConfig: UInt8 = Device.Defaults.autoAddConfig,
    autoAddMaxHops: UInt8 = Device.Defaults.autoAddMaxHops,
    multiAcks: UInt8 = Device.Defaults.multiAcks,
    telemetryModeBase: UInt8 = Device.Defaults.telemetryModeBase,
    telemetryModeLoc: UInt8 = Device.Defaults.telemetryModeLoc,
    telemetryModeEnv: UInt8 = Device.Defaults.telemetryModeEnv,
    advertLocationPolicy: UInt8 = Device.Defaults.advertLocationPolicy,
    lastConnected: Date = Date(),
    lastContactSync: UInt32 = 0,
    isActive: Bool = false,
    ocvPreset: String? = nil,
    appliedRadioPresetID: String? = nil,
    customOCVArrayString: String? = nil,
    connectionMethods: [ConnectionMethod] = [],
    knownRegions: [String] = []
  ) {
    self.id = id
    self.radioID = radioID
    self.publicKey = publicKey
    self.nodeName = nodeName
    self.firmwareVersion = firmwareVersion
    self.firmwareVersionString = firmwareVersionString
    self.manufacturerName = manufacturerName
    self.buildDate = buildDate
    self.maxContacts = maxContacts
    self.maxChannels = maxChannels
    self.frequency = frequency
    self.bandwidth = bandwidth
    self.spreadingFactor = spreadingFactor
    self.codingRate = codingRate
    self.txPower = txPower
    self.maxTxPower = maxTxPower
    self.latitude = latitude
    self.longitude = longitude
    self.blePin = blePin
    self.clientRepeat = clientRepeat
    self.pathHashMode = pathHashMode
    self.defaultFloodScopeName = defaultFloodScopeName
    self.preRepeatFrequency = preRepeatFrequency
    self.preRepeatBandwidth = preRepeatBandwidth
    self.preRepeatSpreadingFactor = preRepeatSpreadingFactor
    self.preRepeatCodingRate = preRepeatCodingRate
    self.manualAddContacts = manualAddContacts
    self.autoAddConfig = autoAddConfig
    self.autoAddMaxHops = autoAddMaxHops
    self.multiAcks = multiAcks
    self.telemetryModeBase = telemetryModeBase
    self.telemetryModeLoc = telemetryModeLoc
    self.telemetryModeEnv = telemetryModeEnv
    self.advertLocationPolicy = advertLocationPolicy
    self.lastConnected = lastConnected
    self.lastContactSync = lastContactSync
    self.isActive = isActive
    self.ocvPreset = ocvPreset
    self.appliedRadioPresetID = appliedRadioPresetID
    self.customOCVArrayString = customOCVArrayString
    self.connectionMethods = connectionMethods
    self.knownRegions = knownRegions
  }

  /// Builds a model instance directly from a DTO. Shared by sync and backup
  /// batch-insert paths so they can't drift on field coverage.
  public convenience init(dto: DeviceDTO) {
    self.init(
      id: dto.id,
      radioID: dto.radioID,
      publicKey: dto.publicKey,
      nodeName: dto.nodeName,
      firmwareVersion: dto.firmwareVersion,
      firmwareVersionString: dto.firmwareVersionString,
      manufacturerName: dto.manufacturerName,
      buildDate: dto.buildDate,
      maxContacts: dto.maxContacts,
      maxChannels: dto.maxChannels,
      frequency: dto.frequency,
      bandwidth: dto.bandwidth,
      spreadingFactor: dto.spreadingFactor,
      codingRate: dto.codingRate,
      txPower: dto.txPower,
      maxTxPower: dto.maxTxPower,
      latitude: dto.latitude,
      longitude: dto.longitude,
      blePin: dto.blePin,
      clientRepeat: dto.clientRepeat,
      pathHashMode: dto.pathHashMode,
      defaultFloodScopeName: dto.defaultFloodScopeName,
      preRepeatFrequency: dto.preRepeatFrequency,
      preRepeatBandwidth: dto.preRepeatBandwidth,
      preRepeatSpreadingFactor: dto.preRepeatSpreadingFactor,
      preRepeatCodingRate: dto.preRepeatCodingRate,
      manualAddContacts: dto.manualAddContacts,
      autoAddConfig: dto.autoAddConfig,
      autoAddMaxHops: dto.autoAddMaxHops,
      multiAcks: dto.multiAcks,
      telemetryModeBase: dto.telemetryModeBase,
      telemetryModeLoc: dto.telemetryModeLoc,
      telemetryModeEnv: dto.telemetryModeEnv,
      advertLocationPolicy: dto.advertLocationPolicy,
      lastConnected: dto.lastConnected,
      lastContactSync: dto.lastContactSync,
      isActive: dto.isActive,
      ocvPreset: dto.ocvPreset,
      appliedRadioPresetID: dto.appliedRadioPresetID,
      customOCVArrayString: dto.customOCVArrayString,
      connectionMethods: dto.connectionMethods,
      knownRegions: dto.knownRegions
    )
  }

  /// Rewrites identity fields on the row matched by Device ID so key rotation and
  /// Ghost reconciliation persist the canonical public key and Radio ID.
  func apply(_ dto: DeviceDTO) {
    radioID = dto.radioID
    publicKey = dto.publicKey
    nodeName = dto.nodeName
    firmwareVersion = dto.firmwareVersion
    firmwareVersionString = dto.firmwareVersionString
    manufacturerName = dto.manufacturerName
    buildDate = dto.buildDate
    maxContacts = dto.maxContacts
    maxChannels = dto.maxChannels
    frequency = dto.frequency
    bandwidth = dto.bandwidth
    spreadingFactor = dto.spreadingFactor
    codingRate = dto.codingRate
    txPower = dto.txPower
    maxTxPower = dto.maxTxPower
    latitude = dto.latitude
    longitude = dto.longitude
    blePin = dto.blePin
    clientRepeat = dto.clientRepeat
    pathHashMode = dto.pathHashMode
    defaultFloodScopeName = dto.defaultFloodScopeName
    preRepeatFrequency = dto.preRepeatFrequency
    preRepeatBandwidth = dto.preRepeatBandwidth
    preRepeatSpreadingFactor = dto.preRepeatSpreadingFactor
    preRepeatCodingRate = dto.preRepeatCodingRate
    manualAddContacts = dto.manualAddContacts
    autoAddConfig = dto.autoAddConfig
    autoAddMaxHops = dto.autoAddMaxHops
    multiAcks = dto.multiAcks
    telemetryModeBase = dto.telemetryModeBase
    telemetryModeLoc = dto.telemetryModeLoc
    telemetryModeEnv = dto.telemetryModeEnv
    advertLocationPolicy = dto.advertLocationPolicy
    lastConnected = dto.lastConnected
    lastContactSync = dto.lastContactSync
    isActive = dto.isActive
    ocvPreset = dto.ocvPreset
    appliedRadioPresetID = dto.appliedRadioPresetID
    customOCVArrayString = dto.customOCVArrayString
    connectionMethods = dto.connectionMethods
    // knownRegions is app-only state owned solely by addDeviceKnownRegion/
    // removeDeviceKnownRegion. It is excluded from this full overwrite so a
    // stale or empty DTO from a read-snapshot-then-save caller cannot erase
    // regions the targeted path committed. First write is Device(dto:) at insert.
  }
}

// MARK: - Sendable DTO

/// A sendable snapshot of Device for cross-actor transfers
public struct DeviceDTO: Sendable, Equatable, Identifiable, Codable {
  public var id: UUID
  public var radioID: UUID
  public var publicKey: Data
  public var nodeName: String
  public var firmwareVersion: UInt8
  public var firmwareVersionString: String
  public var manufacturerName: String
  public var buildDate: String
  public var maxContacts: UInt16
  public var maxChannels: UInt8
  public var frequency: UInt32
  public var bandwidth: UInt32
  public var spreadingFactor: UInt8
  public var codingRate: UInt8
  public var txPower: Int8
  public var maxTxPower: Int8
  public var latitude: Double
  public var longitude: Double
  public var blePin: UInt32
  public var clientRepeat: Bool
  public var pathHashMode: UInt8

  /// Name of the device's persisted default flood scope, or `nil` when cleared. Firmware v11+.
  public var defaultFloodScopeName: String?

  /// The hash size per hop in bytes (1, 2, or 3), derived from ``pathHashMode``.
  public var hashSize: Int {
    Int(pathHashMode) + 1
  }

  /// Hash size per hop in trace packets (1, 2, or 4 bytes), derived from ``pathHashMode``.
  /// Trace protocol uses power-of-2 encoding: `1 << pathHashMode`.
  public var traceHashSize: Int {
    1 << Int(pathHashMode)
  }

  public var hasLocation: Bool {
    let hasNonZero = latitude != 0 || longitude != 0
    guard hasNonZero else { return false }
    return CLLocationCoordinate2DIsValid(
      CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    )
  }

  public var preRepeatFrequency: UInt32?
  public var preRepeatBandwidth: UInt32?
  public var preRepeatSpreadingFactor: UInt8?
  public var preRepeatCodingRate: UInt8?
  public var manualAddContacts: Bool
  public var autoAddConfig: UInt8
  public var autoAddMaxHops: UInt8
  public var multiAcks: UInt8
  public var telemetryModeBase: UInt8
  public var telemetryModeLoc: UInt8
  public var telemetryModeEnv: UInt8
  public var advertLocationPolicy: UInt8
  public var lastConnected: Date
  public var lastContactSync: UInt32
  public var isActive: Bool
  public var ocvPreset: String?
  public var appliedRadioPresetID: String?
  public var customOCVArrayString: String?
  public var connectionMethods: [ConnectionMethod]

  /// The method from the most recent connect. Duplicate rows for the same transport are ignored.
  public var lastUsedConnectionMethod: ConnectionMethod? {
    ConnectionMethod.canonicalized(connectionMethods).last
  }

  /// Peripheral UUID stored on the Bluetooth method.
  public var bluetoothPeripheralID: UUID? {
    for method in connectionMethods {
      if case let .bluetooth(peripheralUUID, _) = method {
        return peripheralUUID
      }
    }
    return nil
  }

  /// The first saved WiFi method. Later WiFi rows are duplicates.
  public var wifiConnectionMethod: ConnectionMethod? {
    for method in connectionMethods where method.isWiFi {
      return method
    }
    return nil
  }

  /// Where a saved-device connect dials. With no methods, Bluetooth uses `id`.
  public var savedDeviceConnectTarget: SavedDeviceConnectTarget {
    switch lastUsedConnectionMethod {
    case let .wifi(host, port, _):
      .wifi(host: host, port: port)
    case .bluetooth, nil:
      .bluetooth(peripheralID: bluetoothPeripheralID ?? id)
    }
  }

  public var knownRegions: [String]

  /// Computed auto-add mode based on manualAddContacts and autoAddConfig
  public var autoAddMode: AutoAddMode {
    AutoAddMode.mode(manualAddContacts: manualAddContacts, autoAddConfig: autoAddConfig)
  }

  /// Whether to auto-add Contact type nodes
  public var autoAddContacts: Bool {
    autoAddConfig & AutoAddConfig.contactsBit != 0
  }

  /// Whether to auto-add Repeater type nodes
  public var autoAddRepeaters: Bool {
    autoAddConfig & AutoAddConfig.repeatersBit != 0
  }

  /// Whether to auto-add Room Server type nodes
  public var autoAddRoomServers: Bool {
    autoAddConfig & AutoAddConfig.roomServersBit != 0
  }

  /// Whether to overwrite oldest non-favorite when storage is full
  public var overwriteOldest: Bool {
    autoAddConfig & AutoAddConfig.overwriteOldestBit != 0
  }

  private static let autoAddConfigMinimumFirmwareVersion: UInt8 = 9
  private static let channelDataMinimumFirmwareVersion: UInt8 = 11
  private static let autoAddMaxHopsMinimumFirmwareVersion: UInt8 = 10
  private static let fractionalTimezoneMinimumFirmwareVersion: UInt8 = 15
  private static let fractionalTimezoneMinimumMajor = 1
  private static let fractionalTimezoneMinimumMinor = 19

  /// Whether the device supports auto-add configuration beyond the manualAddContacts toggle.
  /// Code 8 covers 1.10 through 1.12, so a 1.12 version string still counts before code 9.
  /// `CMD_SEND_CHANNEL_DATA` (MeshCore 1.15.0). Older radios send a channel MCOimg as group text.
  public var supportsChannelData: Bool {
    firmwareVersion >= Self.channelDataMinimumFirmwareVersion
  }

  public static func supportsAutoAddConfig(firmwareVersion: UInt8, version: String) -> Bool {
    firmwareVersion >= autoAddConfigMinimumFirmwareVersion
      || version.isAtLeast(major: 1, minor: 12)
  }

  public var supportsAutoAddConfig: Bool {
    Self.supportsAutoAddConfig(firmwareVersion: firmwareVersion, version: firmwareVersionString)
  }

  /// Whether the device supports auto-add max hops (code 10 or version 1.14).
  public var supportsAutoAddMaxHops: Bool {
    firmwareVersion >= Self.autoAddMaxHopsMinimumFirmwareVersion
      || firmwareVersionString.isAtLeast(major: 1, minor: 14)
  }

  /// Whether the trace command honors a per-trace hash size in its flags byte,
  /// letting a trace use a hash size different from `pathHashMode`. Added in
  /// firmware v1.11.0; FIRMWARE_VER_CODE stayed 8 from v1.10.0 through v1.12.0,
  /// so the version string disambiguates the v1.11/v1.12 window while
  /// firmwareVersion >= 9 (v1.13+) still holds if a fork rewrites the string.
  public var supportsTraceHashSizeOverride: Bool {
    firmwareVersion >= 9 || firmwareVersionString.isAtLeast(major: 1, minor: 11)
  }

  /// Whether this device supports client repeat mode (firmware v9+)
  public var supportsClientRepeat: Bool {
    firmwareVersion >= 9
  }

  /// Whether this device supports path hash mode configuration (firmware v10+)
  public var supportsPathHashMode: Bool {
    firmwareVersion >= 10
  }

  /// Whether this device supports the persisted default flood scope (firmware v11+).
  public var supportsDefaultFloodScope: Bool {
    firmwareVersion >= 11
  }

  /// Whether this device supports forcing un-scoped flood broadcasts that override
  /// the persisted default flood scope (firmware v12+).
  public var supportsUnscopedFloodSend: Bool {
    firmwareVersion >= 12
  }

  /// Whether the radio honors an anonymous request to a non-contact public key,
  /// auto-adding a temporary zero-hop entry so the app can query a nearby repeater
  /// (e.g. for region discovery) without first adding it. Added with
  /// FIRMWARE_VER_CODE 13; the version string covers a fork that leaves it unbumped.
  public var supportsAdHocRepeaterRequest: Bool {
    firmwareVersion >= 13 || firmwareVersionString.isAtLeast(major: 1, minor: 16)
  }

  /// Whether the paired radio accepts `CMD_RUN_CLI_COMMAND` (66). Firmware v14+ (v1.18.0).
  public var supportsRadioCLI: Bool {
    firmwareVersion >= 14
  }

  /// Fractional `tz.offset` landed in v1.19.0 while `FIRMWARE_VER_CODE` stayed 14; code 15+ covers forks that rewrite the string.
  public var supportsFractionalTimezoneOffset: Bool {
    supportsRadioCLI && (
      firmwareVersion >= Self.fractionalTimezoneMinimumFirmwareVersion
        || firmwareVersionString.isAtLeast(
          major: Self.fractionalTimezoneMinimumMajor,
          minor: Self.fractionalTimezoneMinimumMinor
        )
    )
  }

  /// Advertisement location policy interpreted from raw value.
  public var advertLocationPolicyMode: AdvertLocationPolicy {
    AdvertLocationPolicy(rawValue: advertLocationPolicy) ?? .none
  }

  /// Telemetry modes constructed from raw base/location/environment values.
  public var telemetryModes: TelemetryModes {
    TelemetryModes(base: telemetryModeBase, location: telemetryModeLoc, environment: telemetryModeEnv)
  }

  /// Whether location is shared publicly in advertisements.
  public var sharesLocationPublicly: Bool {
    advertLocationPolicy > 0
  }

  /// Whether pre-repeat radio settings are saved for restoration.
  public var hasPreRepeatSettings: Bool {
    preRepeatFrequency != nil && preRepeatBandwidth != nil &&
      preRepeatSpreadingFactor != nil && preRepeatCodingRate != nil
  }

  public init(
    id: UUID,
    radioID: UUID = UUID(),
    publicKey: Data,
    nodeName: String,
    firmwareVersion: UInt8,
    firmwareVersionString: String,
    manufacturerName: String,
    buildDate: String,
    maxContacts: UInt16,
    maxChannels: UInt8,
    frequency: UInt32,
    bandwidth: UInt32,
    spreadingFactor: UInt8,
    codingRate: UInt8,
    txPower: Int8,
    maxTxPower: Int8,
    latitude: Double,
    longitude: Double,
    blePin: UInt32,
    clientRepeat: Bool = false,
    pathHashMode: UInt8 = 0,
    defaultFloodScopeName: String? = nil,
    preRepeatFrequency: UInt32? = nil,
    preRepeatBandwidth: UInt32? = nil,
    preRepeatSpreadingFactor: UInt8? = nil,
    preRepeatCodingRate: UInt8? = nil,
    manualAddContacts: Bool,
    autoAddConfig: UInt8 = 0,
    autoAddMaxHops: UInt8 = 0,
    multiAcks: UInt8,
    telemetryModeBase: UInt8,
    telemetryModeLoc: UInt8,
    telemetryModeEnv: UInt8,
    advertLocationPolicy: UInt8,
    lastConnected: Date,
    lastContactSync: UInt32,
    isActive: Bool,
    ocvPreset: String?,
    customOCVArrayString: String?,
    connectionMethods: [ConnectionMethod] = [],
    knownRegions: [String] = [],
    appliedRadioPresetID: String? = nil
  ) {
    self.id = id
    self.radioID = radioID
    self.publicKey = publicKey
    self.nodeName = nodeName
    self.firmwareVersion = firmwareVersion
    self.firmwareVersionString = firmwareVersionString
    self.manufacturerName = manufacturerName
    self.buildDate = buildDate
    self.maxContacts = maxContacts
    self.maxChannels = maxChannels
    self.frequency = frequency
    self.bandwidth = bandwidth
    self.spreadingFactor = spreadingFactor
    self.codingRate = codingRate
    self.txPower = txPower
    self.maxTxPower = maxTxPower
    self.latitude = latitude
    self.longitude = longitude
    self.blePin = blePin
    self.clientRepeat = clientRepeat
    self.pathHashMode = pathHashMode
    self.defaultFloodScopeName = defaultFloodScopeName
    self.preRepeatFrequency = preRepeatFrequency
    self.preRepeatBandwidth = preRepeatBandwidth
    self.preRepeatSpreadingFactor = preRepeatSpreadingFactor
    self.preRepeatCodingRate = preRepeatCodingRate
    self.manualAddContacts = manualAddContacts
    self.autoAddConfig = autoAddConfig
    self.autoAddMaxHops = autoAddMaxHops
    self.multiAcks = multiAcks
    self.telemetryModeBase = telemetryModeBase
    self.telemetryModeLoc = telemetryModeLoc
    self.telemetryModeEnv = telemetryModeEnv
    self.advertLocationPolicy = advertLocationPolicy
    self.lastConnected = lastConnected
    self.lastContactSync = lastContactSync
    self.isActive = isActive
    self.ocvPreset = ocvPreset
    self.customOCVArrayString = customOCVArrayString
    self.connectionMethods = connectionMethods
    self.knownRegions = knownRegions
    self.appliedRadioPresetID = appliedRadioPresetID
  }

  public init(from device: Device) {
    id = device.id
    radioID = device.radioID
    publicKey = device.publicKey
    nodeName = device.nodeName
    firmwareVersion = device.firmwareVersion
    firmwareVersionString = device.firmwareVersionString
    manufacturerName = device.manufacturerName
    buildDate = device.buildDate
    maxContacts = device.maxContacts
    maxChannels = device.maxChannels
    frequency = device.frequency
    bandwidth = device.bandwidth
    spreadingFactor = device.spreadingFactor
    codingRate = device.codingRate
    txPower = device.txPower
    maxTxPower = device.maxTxPower
    latitude = device.latitude
    longitude = device.longitude
    blePin = device.blePin
    clientRepeat = device.clientRepeat
    pathHashMode = device.pathHashMode
    defaultFloodScopeName = device.defaultFloodScopeName
    preRepeatFrequency = device.preRepeatFrequency
    preRepeatBandwidth = device.preRepeatBandwidth
    preRepeatSpreadingFactor = device.preRepeatSpreadingFactor
    preRepeatCodingRate = device.preRepeatCodingRate
    manualAddContacts = device.manualAddContacts
    autoAddConfig = device.autoAddConfig
    autoAddMaxHops = device.autoAddMaxHops
    multiAcks = device.multiAcks
    telemetryModeBase = device.telemetryModeBase
    telemetryModeLoc = device.telemetryModeLoc
    telemetryModeEnv = device.telemetryModeEnv
    advertLocationPolicy = device.advertLocationPolicy
    lastConnected = device.lastConnected
    lastContactSync = device.lastContactSync
    isActive = device.isActive
    ocvPreset = device.ocvPreset
    appliedRadioPresetID = device.appliedRadioPresetID
    customOCVArrayString = device.customOCVArrayString
    connectionMethods = device.connectionMethods
    knownRegions = device.knownRegions
  }

  /// The 6-byte public key prefix used for identifying messages
  public var publicKeyPrefix: Data {
    publicKey.prefix(6)
  }

  /// Returns a new DeviceDTO with the given mutations applied.
  public func copy(_ mutations: (inout DeviceDTO) -> Void) -> DeviceDTO {
    var copy = self
    mutations(&copy)
    return copy
  }

  /// The active OCV array for this device (preset or custom)
  public var activeOCVArray: [Int] {
    // If custom preset with valid custom string, parse it
    if ocvPreset == OCVPreset.custom.rawValue, let customString = customOCVArrayString {
      let parsed = customString.split(separator: ",")
        .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      if parsed.count == 11 {
        return parsed
      }
    }

    // Use preset if set
    if let presetName = ocvPreset, let preset = OCVPreset(rawValue: presetName) {
      return preset.ocvArray
    }

    // Default to Li-Ion
    return OCVPreset.liIon.ocvArray
  }

  /// Copies one refresh onto this device. Device ID, Radio ID, and local metadata stay.
  public func applyingRefresh(_ mapped: DeviceDTO) -> DeviceDTO {
    copy {
      $0.publicKey = mapped.publicKey
      $0.nodeName = mapped.nodeName
      $0.latitude = mapped.latitude
      $0.longitude = mapped.longitude
      $0.frequency = mapped.frequency
      $0.bandwidth = mapped.bandwidth
      $0.spreadingFactor = mapped.spreadingFactor
      $0.codingRate = mapped.codingRate
      $0.txPower = mapped.txPower
      $0.manualAddContacts = mapped.manualAddContacts
      $0.multiAcks = mapped.multiAcks
      $0.telemetryModeBase = mapped.telemetryModeBase
      $0.telemetryModeLoc = mapped.telemetryModeLoc
      $0.telemetryModeEnv = mapped.telemetryModeEnv
      $0.advertLocationPolicy = mapped.advertLocationPolicy
      $0.appliedRadioPresetID = mapped.appliedRadioPresetID
    }
  }

  /// Returns a new DeviceDTO with settings updated from SelfInfo.
  /// Used after device settings are changed via SettingsService.
  public func updating(from selfInfo: MeshCore.SelfInfo) -> DeviceDTO {
    copy {
      $0.publicKey = selfInfo.publicKey
      $0.nodeName = selfInfo.name
      $0.frequency = UInt32(selfInfo.radioFrequency * 1000)
      $0.bandwidth = UInt32(selfInfo.radioBandwidth * 1000)
      $0.spreadingFactor = selfInfo.radioSpreadingFactor
      $0.codingRate = selfInfo.radioCodingRate
      $0.txPower = selfInfo.txPower
      $0.latitude = selfInfo.latitude
      $0.longitude = selfInfo.longitude
      $0.manualAddContacts = selfInfo.manualAddContacts
      $0.multiAcks = selfInfo.multiAcks
      $0.telemetryModeBase = selfInfo.telemetryModeBase
      $0.telemetryModeLoc = selfInfo.telemetryModeLocation
      $0.telemetryModeEnv = selfInfo.telemetryModeEnvironment
      $0.advertLocationPolicy = selfInfo.advertisementLocationPolicy
    }
  }

  /// Returns a new DeviceDTO with current radio settings saved as pre-repeat settings.
  public func savingPreRepeatSettings() -> DeviceDTO {
    copy {
      $0.preRepeatFrequency = frequency
      $0.preRepeatBandwidth = bandwidth
      $0.preRepeatSpreadingFactor = spreadingFactor
      $0.preRepeatCodingRate = codingRate
    }
  }

  /// Returns a new DeviceDTO with pre-repeat settings cleared.
  public func clearingPreRepeatSettings() -> DeviceDTO {
    copy {
      $0.preRepeatFrequency = nil
      $0.preRepeatBandwidth = nil
      $0.preRepeatSpreadingFactor = nil
      $0.preRepeatCodingRate = nil
    }
  }

  /// Returns a copy with `isActive` cleared and any Bluetooth connection
  /// methods stripped. Used on backup import so a restored device isn't
  /// mistaken for the currently-connected radio, and so legacy backups
  /// that shipped stale `CBPeripheral.identifier` values don't produce a
  /// permanently-disabled row in `DeviceSelectionSheet`.
  public func cleanedForImport() -> DeviceDTO {
    copy {
      $0.isActive = false
      $0.connectionMethods = connectionMethods.filter { !$0.isBluetooth }
    }
  }

  /// Returns a copy with radio configuration fields reset to safe defaults,
  /// the surrogate `id` reset to a fresh UUID, and any Bluetooth connection
  /// methods removed. Used during backup export to avoid exposing BLE PIN,
  /// frequency, or the source phone's peripheral UUID. `Device.id` is reset for
  /// every row, including a WiFi-only row, so that id never travels in the backup.
  /// Peripheral UUIDs are only meaningful on the phone that paired the radio and
  /// are not portable across installs. WiFi connection methods are intentionally retained
  /// (restore-then-reconnect reads them) and are disclosed in the pre-export
  /// Security Notice. `publicKey`/`radioID` are preserved as the
  /// reconciliation/partition keys; import re-mints `id` again on insert.
  public func redactedForBackup() -> DeviceDTO {
    copy {
      $0.id = UUID()
      $0.frequency = Device.Defaults.frequency
      $0.bandwidth = Device.Defaults.bandwidth
      $0.spreadingFactor = Device.Defaults.spreadingFactor
      $0.codingRate = Device.Defaults.codingRate
      $0.appliedRadioPresetID = nil
      $0.txPower = Device.Defaults.txPower
      $0.maxTxPower = Device.Defaults.maxTxPower
      $0.latitude = Device.Defaults.latitude
      $0.longitude = Device.Defaults.longitude
      $0.blePin = Device.Defaults.blePin
      $0.clientRepeat = Device.Defaults.clientRepeat
      $0.pathHashMode = Device.Defaults.pathHashMode
      $0.preRepeatFrequency = Device.Defaults.preRepeatFrequency
      $0.preRepeatBandwidth = Device.Defaults.preRepeatBandwidth
      $0.preRepeatSpreadingFactor = Device.Defaults.preRepeatSpreadingFactor
      $0.preRepeatCodingRate = Device.Defaults.preRepeatCodingRate
      $0.manualAddContacts = Device.Defaults.manualAddContacts
      $0.autoAddConfig = Device.Defaults.autoAddConfig
      $0.autoAddMaxHops = Device.Defaults.autoAddMaxHops
      $0.multiAcks = Device.Defaults.multiAcks
      $0.telemetryModeBase = Device.Defaults.telemetryModeBase
      $0.telemetryModeLoc = Device.Defaults.telemetryModeLoc
      $0.telemetryModeEnv = Device.Defaults.telemetryModeEnv
      $0.advertLocationPolicy = Device.Defaults.advertLocationPolicy
      $0.connectionMethods = connectionMethods.filter { !$0.isBluetooth }
    }
  }
}

// MARK: - Shared Defaults

public extension Device {
  /// Radio and location defaults used by `Device.init` and by
  /// `DeviceDTO.redactedForBackup()`. One source of truth keeps the two
  /// paths from drifting — a future default change will flow through
  /// exported backups automatically.
  enum Defaults {
    public static let frequency: UInt32 = 915_000
    public static let bandwidth: UInt32 = 250_000
    public static let spreadingFactor: UInt8 = 10
    public static let codingRate: UInt8 = 5
    public static let txPower: Int8 = 20
    public static let maxTxPower: Int8 = 20
    public static let latitude: Double = 0
    public static let longitude: Double = 0
    public static let blePin: UInt32 = 0
    public static let clientRepeat: Bool = false
    public static let pathHashMode: UInt8 = 0
    public static let defaultFloodScopeName: String? = nil
    public static let preRepeatFrequency: UInt32? = nil
    public static let preRepeatBandwidth: UInt32? = nil
    public static let preRepeatSpreadingFactor: UInt8? = nil
    public static let preRepeatCodingRate: UInt8? = nil
    public static let manualAddContacts: Bool = false
    public static let autoAddConfig: UInt8 = 0
    public static let autoAddMaxHops: UInt8 = 0
    public static let multiAcks: UInt8 = 2
    public static let telemetryModeBase: UInt8 = 2
    public static let telemetryModeLoc: UInt8 = 0
    public static let telemetryModeEnv: UInt8 = 0
    public static let advertLocationPolicy: UInt8 = 0
  }
}

// MARK: - Version String Comparison

public extension String {
  /// True when the first major.minor pair is at least the required version.
  /// Accepts "v1.12.0", "1.12", and CLI banners like "MeshCore v1.15.0 (2025-04-18)".
  func isAtLeast(major requiredMajor: Int, minor requiredMinor: Int) -> Bool {
    guard let (major, minor) = firstMajorMinorVersion else { return false }
    if major > requiredMajor { return true }
    if major < requiredMajor { return false }
    return minor >= requiredMinor
  }

  private var firstMajorMinorVersion: (Int, Int)? {
    for token in split(whereSeparator: { !$0.isNumber && $0 != "." }) {
      let parts = token.split(separator: ".")
      if parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) {
        return (major, minor)
      }
    }
    return nil
  }
}
