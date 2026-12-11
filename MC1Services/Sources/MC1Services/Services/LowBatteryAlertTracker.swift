import Foundation

/// Thresholds already announced for each radio, so a reconnect does not repeat them.
public struct LowBatteryAlertTracker: Sendable, Equatable {
  private var notified: [UUID: Set<Int>] = [:]

  public init() {}

  public mutating func rearmRecovered(percentage: Int, for radioID: UUID) {
    guard var armed = notified[radioID] else { return }
    let hysteresis = LowBatteryAlertPolicy.rearmHysteresis
    armed = armed.filter { percentage < $0 + hysteresis }
    notified[radioID] = armed.isEmpty ? nil : armed
  }

  public func unnotifiedCrossedThresholds(
    percentage: Int,
    for radioID: UUID,
    policy: LowBatteryAlertPolicy
  ) -> [Int] {
    let already = notified[radioID] ?? []
    return policy.thresholds.filter { percentage <= $0 && !already.contains($0) }
  }

  public mutating func markNotified(_ thresholds: [Int], for radioID: UUID) {
    guard !thresholds.isEmpty else { return }
    var armed = notified[radioID] ?? []
    armed.formUnion(thresholds)
    notified[radioID] = armed
  }

  public mutating func unmarkNotified(_ thresholds: [Int], for radioID: UUID) {
    guard var armed = notified[radioID] else { return }
    armed.subtract(thresholds)
    notified[radioID] = armed.isEmpty ? nil : armed
  }
}
