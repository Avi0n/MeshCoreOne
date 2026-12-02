import Foundation
@testable import MC1Services
import Testing

@Suite("DevicePreferenceStore Tests")
struct DevicePreferenceStoreTests {
  @Test
  func `Auto-update location defaults to false`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    #expect(store.isAutoUpdateLocationEnabled(radioID: UUID()) == false)
  }

  @Test
  func `GPS source defaults to phone`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    #expect(store.gpsSource(radioID: UUID()) == .phone)
  }

  @Test
  func `Auto-update values are scoped per radio`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    let radioA = UUID()
    let radioB = UUID()

    store.setAutoUpdateLocationEnabled(true, radioID: radioA)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioA) == true)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioB) == false)

    store.setAutoUpdateLocationEnabled(true, radioID: radioB)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioA) == true)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioB) == true)

    store.setAutoUpdateLocationEnabled(false, radioID: radioA)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioA) == false)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioB) == true)
  }

  @Test
  func `GPS source values are scoped per radio`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    let radioA = UUID()
    let radioB = UUID()

    store.setGPSSource(.device, radioID: radioA)
    #expect(store.gpsSource(radioID: radioA) == .device)
    #expect(store.gpsSource(radioID: radioB) == .phone)

    store.setGPSSource(.device, radioID: radioB)
    #expect(store.gpsSource(radioID: radioA) == .device)
    #expect(store.gpsSource(radioID: radioB) == .device)

    store.setGPSSource(.phone, radioID: radioA)
    #expect(store.gpsSource(radioID: radioA) == .phone)
    #expect(store.gpsSource(radioID: radioB) == .device)
  }

  @Test
  func `hasSetGPSSource returns false when no source has been set`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    #expect(store.hasSetGPSSource(radioID: UUID()) == false)
  }

  @Test
  func `hasSetGPSSource returns true after setting a source`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    let radioID = UUID()

    #expect(store.hasSetGPSSource(radioID: radioID) == false)
    store.setGPSSource(.phone, radioID: radioID)
    #expect(store.hasSetGPSSource(radioID: radioID) == true)
  }

  @Test
  func `Setting and getting round-trips correctly`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    let radioID = UUID()

    store.setAutoUpdateLocationEnabled(true, radioID: radioID)
    store.setGPSSource(.device, radioID: radioID)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioID) == true)
    #expect(store.gpsSource(radioID: radioID) == .device)

    store.setAutoUpdateLocationEnabled(false, radioID: radioID)
    store.setGPSSource(.phone, radioID: radioID)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioID) == false)
    #expect(store.gpsSource(radioID: radioID) == .phone)
  }

  @Test
  func `migrateLegacyKeys copies values including explicit false and does not overwrite existing radioID keys`() throws {
    let suite = "DevicePreferenceStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = DevicePreferenceStore(userDefaults: defaults)
    let deviceID = UUID()
    let radioID = UUID()
    defaults.set(true, forKey: "device.\(deviceID.uuidString).autoUpdateLocation")
    defaults.set(GPSSource.device.rawValue, forKey: "device.\(deviceID.uuidString).gpsSource")

    DevicePreferenceStore.migrateLegacyKeys(from: deviceID, to: radioID, in: defaults)

    #expect(store.isAutoUpdateLocationEnabled(radioID: radioID))
    #expect(store.gpsSource(radioID: radioID) == .device)
    #expect(defaults.object(forKey: "device.\(deviceID.uuidString).autoUpdateLocation") == nil)
    #expect(defaults.object(forKey: "device.\(deviceID.uuidString).gpsSource") == nil)

    let deviceB = UUID()
    let radioB = UUID()
    defaults.set(false, forKey: "device.\(radioB.uuidString).autoUpdateLocation")
    defaults.set(true, forKey: "device.\(deviceB.uuidString).autoUpdateLocation")
    defaults.set(GPSSource.phone.rawValue, forKey: "device.\(radioB.uuidString).gpsSource")
    defaults.set(GPSSource.device.rawValue, forKey: "device.\(deviceB.uuidString).gpsSource")

    DevicePreferenceStore.migrateLegacyKeys(from: deviceB, to: radioB, in: defaults)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioB) == false)
    #expect(store.gpsSource(radioID: radioB) == .phone)
    #expect(defaults.object(forKey: "device.\(deviceB.uuidString).autoUpdateLocation") == nil)

    DevicePreferenceStore.migrateLegacyKeys(from: radioID, to: radioID, in: defaults)
    #expect(store.isAutoUpdateLocationEnabled(radioID: radioID))
    #expect(store.gpsSource(radioID: radioID) == .device)
  }
}
