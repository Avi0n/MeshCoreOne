import Foundation

public struct DevicePreferenceStore {
  private let userDefaults: UserDefaults

  public init(userDefaults: UserDefaults = .standard) {
    self.userDefaults = userDefaults
  }

  // MARK: - Auto-Update Location

  public func isAutoUpdateLocationEnabled(radioID: UUID) -> Bool {
    userDefaults.bool(forKey: Self.autoUpdateLocationKey(radioID: radioID))
  }

  public func setAutoUpdateLocationEnabled(_ enabled: Bool, radioID: UUID) {
    userDefaults.set(enabled, forKey: Self.autoUpdateLocationKey(radioID: radioID))
  }

  // MARK: - GPS Source

  public func gpsSource(radioID: UUID) -> GPSSource {
    guard let raw = userDefaults.string(forKey: Self.gpsSourceKey(radioID: radioID)),
          let source = GPSSource(rawValue: raw) else {
      return .phone
    }
    return source
  }

  public func hasSetGPSSource(radioID: UUID) -> Bool {
    userDefaults.string(forKey: Self.gpsSourceKey(radioID: radioID)) != nil
  }

  public func setGPSSource(_ source: GPSSource, radioID: UUID) {
    userDefaults.set(source.rawValue, forKey: Self.gpsSourceKey(radioID: radioID))
  }

  // MARK: - Migration

  public static func migrateLegacyKeys(
    from deviceID: UUID,
    to radioID: UUID,
    in defaults: UserDefaults
  ) {
    guard deviceID != radioID else { return }

    let oldAutoKey = autoUpdateLocationKey(radioID: deviceID)
    let newAutoKey = autoUpdateLocationKey(radioID: radioID)
    if let existingAuto = defaults.object(forKey: oldAutoKey) {
      if defaults.object(forKey: newAutoKey) == nil {
        defaults.set(existingAuto, forKey: newAutoKey)
      }
      defaults.removeObject(forKey: oldAutoKey)
    }

    let oldSourceKey = gpsSourceKey(radioID: deviceID)
    let newSourceKey = gpsSourceKey(radioID: radioID)
    if let existingSource = defaults.object(forKey: oldSourceKey) {
      if defaults.object(forKey: newSourceKey) == nil {
        defaults.set(existingSource, forKey: newSourceKey)
      }
      defaults.removeObject(forKey: oldSourceKey)
    }
  }

  // MARK: - Keys

  private static func autoUpdateLocationKey(radioID: UUID) -> String {
    "device.\(radioID.uuidString).autoUpdateLocation"
  }

  private static func gpsSourceKey(radioID: UUID) -> String {
    "device.\(radioID.uuidString).gpsSource"
  }
}
