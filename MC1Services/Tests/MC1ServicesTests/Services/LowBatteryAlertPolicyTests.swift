import Foundation
@testable import MC1Services
import Testing

@Suite("Low battery alert policy")
struct LowBatteryAlertPolicyTests {
  @Test
  func `a missing preference is 20 percent`() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let policy = LowBatteryAlertPolicy.current(defaults: defaults)
    #expect(policy.threshold == 20)
    #expect(policy.thresholds == [20, 5])
  }

  @Test
  func `every picker value round-trips and builds the alert ladder`() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    for value in LowBatteryAlertPolicy.allowedThresholds {
      defaults.set(value, forKey: AppStorageKey.lowBatteryThreshold.rawValue)
      let policy = LowBatteryAlertPolicy.current(defaults: defaults)
      #expect(policy.threshold == value)
      if value == LowBatteryAlertPolicy.criticalFloor {
        #expect(policy.thresholds == [LowBatteryAlertPolicy.criticalFloor])
      } else {
        #expect(policy.thresholds == [value, LowBatteryAlertPolicy.criticalFloor])
      }
    }
  }

  @Test
  func `out of range values normalize to a 5 percent step`() {
    #expect(LowBatteryAlertPolicy.normalizedThreshold(-4) == 5)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(0) == 5)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(4) == 5)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(7) == 5)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(8) == 10)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(12) == 10)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(13) == 15)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(22) == 20)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(23) == 25)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(27) == 25)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(28) == 30)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(31) == 30)
    #expect(LowBatteryAlertPolicy.normalizedThreshold(100) == 30)
    for value in LowBatteryAlertPolicy.allowedThresholds {
      #expect(LowBatteryAlertPolicy.normalizedThreshold(value) == value)
    }
  }

  @Test
  func `reading a corrupt stored value does not rewrite it`() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(23, forKey: AppStorageKey.lowBatteryThreshold.rawValue)
    #expect(LowBatteryAlertPolicy.current(defaults: defaults).threshold == 25)
    #expect(defaults.integer(forKey: AppStorageKey.lowBatteryThreshold.rawValue) == 23)
  }

  @Test
  @MainActor
  func `the settings store writes the normalized percentage`() {
    let (defaults, suiteName) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = NotificationPreferencesStore(defaults: defaults)
    #expect(store.lowBatteryThreshold == LowBatteryAlertPolicy.defaultThreshold)
    store.lowBatteryThreshold = 23
    #expect(store.lowBatteryThreshold == 25)
    #expect(defaults.integer(forKey: AppStorageKey.lowBatteryThreshold.rawValue) == 25)
    #expect(NotificationPreferences(defaults: defaults).lowBatteryThreshold == 25)
  }

  private func makeDefaults() -> (UserDefaults, String) {
    let name = "test.low-battery-policy.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return (defaults, name)
  }
}
