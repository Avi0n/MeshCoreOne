import Foundation

/// Keeps a paired radio's `tz.offset` aligned with the phone's current offset.
@MainActor
enum RadioTimezone {
  private static let minHours = -12
  private static let maxHours = 14
  private static let quartersPerHour = 4
  private static let secondsPerQuarterHour = 900
  private static let minQuarterHours = minHours * quartersPerHour
  private static let maxQuarterHours = maxHours * quartersPerHour
  private static let quarterHourSuffixes = ["", ".25", ".5", ".75"]
  private static let logger = PersistentLogger(subsystem: "com.mc1", category: "RadioTimezone")

  /// Quarter-hour offset in -12...14 hours, or nil when unsupported or out of range.
  static func offsetQuarterHours(secondsFromGMT: Int, allowFractional: Bool) -> Int? {
    guard secondsFromGMT % secondsPerQuarterHour == 0 else { return nil }
    let quarterHours = secondsFromGMT / secondsPerQuarterHour
    guard allowFractional || quarterHours % quartersPerHour == 0,
          (minQuarterHours...maxQuarterHours).contains(quarterHours) else { return nil }
    return quarterHours
  }

  static func cliValue(forQuarterHours quarterHours: Int) -> String {
    let sign = quarterHours < 0 ? "-" : ""
    let absoluteQuarters = abs(quarterHours)
    let wholeHours = absoluteQuarters / quartersPerHour
    let suffix = quarterHourSuffixes[absoluteQuarters % quartersPerHour]
    return "\(sign)\(wholeHours)\(suffix)"
  }

  /// Writes the phone offset only when the radio differs. A bad reply is logged and does not block promotion.
  /// `stillCurrent` is checked after the read so a replaced connection is not written.
  static func syncIfNeeded(
    supportsRadioCLI: Bool,
    supportsFractionalOffset: Bool,
    secondsFromGMT: Int,
    settings: SettingsService,
    stillCurrent: @MainActor () -> Bool
  ) async {
    guard supportsRadioCLI,
          let quarterHours = offsetQuarterHours(
            secondsFromGMT: secondsFromGMT,
            allowFractional: supportsFractionalOffset
          ) else { return }
    do {
      let current = try await settings.getRadioCLIValue(RadioCLIKey.timezoneOffset)
      guard stillCurrent() else { return }
      guard let current else { return }
      let expectedHours = Double(quarterHours) / Double(quartersPerHour)
      if let parsed = Double(current.trimmingCharacters(in: .whitespacesAndNewlines)),
         parsed.isFinite,
         parsed == expectedHours {
        return
      }
      try await settings.setRadioCLIValue(
        RadioCLIKey.timezoneOffset,
        to: cliValue(forQuarterHours: quarterHours)
      )
    } catch {
      logger.warning("Failed to sync radio timezone: \(error.localizedDescription)")
    }
  }
}
