import Foundation

public enum MessageRetentionPeriod: Int, CaseIterable, Sendable, Hashable, Identifiable {
  case oneDay = 1
  case sevenDays = 7
  case fourteenDays = 14
  case thirtyDays = 30
  case forever = 0

  public var id: Int {
    rawValue
  }

  public static let displayOrder: [MessageRetentionPeriod] = [
    .oneDay,
    .sevenDays,
    .fourteenDays,
    .thirtyDays,
    .forever,
  ]

  public static let secondsPerDay: TimeInterval = 86400

  public var days: Int? {
    self == .forever ? nil : rawValue
  }

  public func cutoffDate(relativeTo now: Date = .now) -> Date? {
    guard let days else { return nil }
    return now.addingTimeInterval(-TimeInterval(days) * Self.secondsPerDay)
  }

  public func isShorter(than other: MessageRetentionPeriod) -> Bool {
    switch (self, other) {
    case (.forever, _):
      false
    case (_, .forever):
      true
    default:
      rawValue < other.rawValue
    }
  }

  public init(storedRawValue: Int) {
    self = MessageRetentionPeriod(rawValue: storedRawValue) ?? .forever
  }
}
