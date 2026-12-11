import Foundation

/// Chosen low-battery alert percentage, plus the fixed critical floor.
public struct LowBatteryAlertPolicy: Sendable, Equatable {
  public static let criticalFloor = 5
  public static let maximumThreshold = 30
  public static let thresholdStep = 5
  public static let defaultThreshold = 20
  public static let rearmHysteresis = 5
  public static let allowedThresholds: [Int] = Array(
    stride(from: criticalFloor, through: maximumThreshold, by: thresholdStep)
  )

  public let threshold: Int

  public init(threshold: Int) {
    self.threshold = Self.normalizedThreshold(threshold)
  }

  /// Active alert levels, highest first. The critical floor is included once.
  public var thresholds: [Int] {
    if threshold == Self.criticalFloor {
      [Self.criticalFloor]
    } else {
      [threshold, Self.criticalFloor]
    }
  }

  public static func normalizedThreshold(_ value: Int) -> Int {
    let clamped = min(max(value, criticalFloor), maximumThreshold)
    let remainder = clamped % thresholdStep
    guard remainder != 0 else { return clamped }
    let roundedDown = clamped - remainder
    let rounded = remainder * 2 >= thresholdStep ? roundedDown + thresholdStep : roundedDown
    return min(rounded, maximumThreshold)
  }

  public static func current(defaults: UserDefaults = .standard) -> LowBatteryAlertPolicy {
    let stored = defaults.object(forKey: AppStorageKey.lowBatteryThreshold.rawValue) as? Int
    return LowBatteryAlertPolicy(threshold: stored ?? defaultThreshold)
  }
}
