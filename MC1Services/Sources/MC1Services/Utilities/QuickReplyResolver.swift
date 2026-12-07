import Foundation

public enum QuickReplyResolver {
  public enum Resolution: Sendable, Equatable {
    case resolved(String)
    case unavailable(QuickReplyToken?)

    public var text: String? {
      guard case let .resolved(value) = self else { return nil }
      return value
    }
  }

  private enum Constants {
    static let posixLocale = Locale(identifier: "en_US_POSIX")
    static let utcTimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    static let zeroHopHopsLabel = "0h"
    static let hopCountSuffix = "h"
    static let snrScale = 10.0
    static let minLatitude = -90.0
    static let maxLatitude = 90.0
    static let minLongitude = -180.0
    static let maxLongitude = 180.0
    static let clampedMaxLatitude = 89.999999
    static let clampedMaxLongitude = 179.999999
    static let latitudeOffset = 90.0
    static let longitudeOffset = 180.0
    static let fieldLongitudeDegrees = 20.0
    static let fieldLatitudeDegrees = 10.0
    static let squareLongitudeDegrees = 2.0
    static let squareLatitudeDegrees = 1.0
    static let subsquaresPerSquare = 24.0
    static let fieldCount = 18
    static let squareCount = 10
    static let subsquareCount = 24
    static let asciiUpperA = 65
    static let asciiLowerA = 97
    static let asciiZero = 48
  }

  public static func resolve(
    _ template: QuickReplyTemplate,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> String? {
    resolveDetailed(template, context: context, format: format).text
  }

  public static func resolveDetailed(
    _ template: QuickReplyTemplate,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> Resolution {
    var output = ""
    for segment in template.segments {
      switch segment {
      case let .text(text):
        output += text
      case let .token(token):
        guard let resolved = resolveToken(token, context: context, format: format) else {
          return .unavailable(token)
        }
        output += resolved
      }
    }
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .unavailable(nil) }
    return .resolved(trimmed)
  }

  public static func maidenheadGrid(latitude: Double, longitude: Double) -> String? {
    guard isValidCoordinate(latitude: latitude, longitude: longitude) else { return nil }
    let safeLat = min(latitude, Constants.clampedMaxLatitude)
    let safeLon = min(longitude, Constants.clampedMaxLongitude)
    let adjustedLon = safeLon + Constants.longitudeOffset
    let adjustedLat = safeLat + Constants.latitudeOffset

    let fieldLon = min(Int(adjustedLon / Constants.fieldLongitudeDegrees), Constants.fieldCount - 1)
    let fieldLat = min(Int(adjustedLat / Constants.fieldLatitudeDegrees), Constants.fieldCount - 1)

    let remLonField = adjustedLon - (Double(fieldLon) * Constants.fieldLongitudeDegrees)
    let remLatField = adjustedLat - (Double(fieldLat) * Constants.fieldLatitudeDegrees)

    let squareLon = min(Int(remLonField / Constants.squareLongitudeDegrees), Constants.squareCount - 1)
    let squareLat = min(Int(remLatField / Constants.squareLatitudeDegrees), Constants.squareCount - 1)

    let remLonSquare = remLonField - (Double(squareLon) * Constants.squareLongitudeDegrees)
    let remLatSquare = remLatField - (Double(squareLat) * Constants.squareLatitudeDegrees)

    let subLon = min(
      Int((remLonSquare / Constants.squareLongitudeDegrees) * Constants.subsquaresPerSquare),
      Constants.subsquareCount - 1
    )
    let subLat = min(
      Int((remLatSquare / Constants.squareLatitudeDegrees) * Constants.subsquaresPerSquare),
      Constants.subsquareCount - 1
    )

    let scalars = [
      Constants.asciiUpperA + fieldLon,
      Constants.asciiUpperA + fieldLat,
      Constants.asciiZero + squareLon,
      Constants.asciiZero + squareLat,
      Constants.asciiLowerA + subLon,
      Constants.asciiLowerA + subLat
    ]
    return String(scalars.compactMap(UnicodeScalar.init).map(Character.init))
  }

  private static func resolveToken(
    _ token: QuickReplyToken,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> String? {
    if token.requiresMessageContext {
      return resolveMessageToken(token, context: context, format: format)
    }
    return resolveSharedToken(token, context: context)
  }

  private static func resolveMessageToken(
    _ token: QuickReplyToken,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> String? {
    guard context.hasMessageContext else { return nil }
    switch token {
    case .path:
      return resolvePath(context: context, format: format)

    case .hops:
      guard !context.isPathUnavailable else { return nil }
      if context.isZeroHop || context.pathHops.isEmpty {
        return Constants.zeroHopHopsLabel
      }
      return "\(context.pathHops.count)\(Constants.hopCountSuffix)"

    case .firstHop:
      return resolveSingleHop(context.pathHops.first, context: context, format: format)

    case .lastHop:
      return resolveSingleHop(context.pathHops.last, context: context, format: format)

    case .firstHopName:
      return resolveNamedHop(context.firstHopName, fallbackHop: context.pathHops.first, context: context, format: format)

    case .lastHopName:
      return resolveNamedHop(context.lastHopName, fallbackHop: context.pathHops.last, context: context, format: format)

    case .sender:
      guard let raw = trimmedNonEmpty(context.senderName) else { return nil }
      return MentionUtilities.createMention(for: raw)

    case .snr:
      guard let snr = context.snr else { return nil }
      return formatSNR(snr)

    case .rssi:
      guard let rssi = context.rssi else { return nil }
      return "\(rssi) dBm"

    case .msgTime:
      guard let receivedAt = context.messageReceivedAt else { return nil }
      return formatClockTime(receivedAt, timeZone: context.timeZone)

    case .arrivals:
      guard let count = context.arrivalCount, count > 0 else { return nil }
      return "\(count)"

    default:
      return nil
    }
  }

  private static func resolveSharedToken(
    _ token: QuickReplyToken,
    context: QuickReplyContext
  ) -> String? {
    switch token {
    case .time:
      return formatClockTime(context.now, timeZone: context.timeZone)

    case .utc:
      return formatClockTime(context.now, timeZone: Constants.utcTimeZone) + "Z"

    case .date:
      return formatISODate(context.now, timeZone: context.timeZone)

    case .battery:
      guard let percent = context.batteryPercent else { return nil }
      return "\(percent)%"

    case .voltage:
      guard let voltage = context.batteryVoltage, voltage.isFinite else { return nil }
      return String(format: "%.2fV", locale: Constants.posixLocale, voltage)

    case .region:
      return trimmedNonEmpty(context.region)

    case .grid:
      guard let latitude = context.latitude, let longitude = context.longitude else { return nil }
      return maidenheadGrid(latitude: latitude, longitude: longitude)

    case .coords:
      guard let latitude = context.latitude,
            let longitude = context.longitude,
            isValidCoordinate(latitude: latitude, longitude: longitude) else {
        return nil
      }
      return String(format: "%.6f, %.6f", locale: Constants.posixLocale, latitude, longitude)

    case .altitude:
      guard let meters = context.altitudeMeters, meters.isFinite else { return nil }
      return formatAltitude(meters: meters, locale: context.locale)

    default:
      return nil
    }
  }

  private static func resolvePath(context: QuickReplyContext, format: QuickReplyPathFormat) -> String? {
    guard !context.isPathUnavailable else { return nil }
    if context.isZeroHop || context.pathHops.isEmpty {
      return format.zeroHopStyle.wireText
    }
    return context.pathHops
      .map { formatHex($0, uppercase: format.uppercaseHex) }
      .joined(separator: format.separator.string)
  }

  private static func resolveSingleHop(
    _ hop: String?,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> String? {
    guard !context.isPathUnavailable, !context.isZeroHop, let hop else { return nil }
    return formatHex(hop, uppercase: format.uppercaseHex)
  }

  private static func resolveNamedHop(
    _ name: String?,
    fallbackHop: String?,
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> String? {
    guard !context.isPathUnavailable, !context.isZeroHop, let fallbackHop else { return nil }
    if let resolvedName = trimmedNonEmpty(name) {
      return resolvedName
    }
    return formatHex(fallbackHop, uppercase: format.uppercaseHex)
  }

  private static func trimmedNonEmpty(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func isValidCoordinate(latitude: Double, longitude: Double) -> Bool {
    latitude.isFinite
      && longitude.isFinite
      && (Constants.minLatitude...Constants.maxLatitude).contains(latitude)
      && (Constants.minLongitude...Constants.maxLongitude).contains(longitude)
  }

  private static func formatHex(_ hop: String, uppercase: Bool) -> String {
    uppercase ? hop.uppercased() : hop.lowercased()
  }

  private static func formatClockTime(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.hour, .minute], from: date)
    let hour = components.hour ?? 0
    let minute = components.minute ?? 0
    return String(format: "%02d:%02d", locale: Constants.posixLocale, hour, minute)
  }

  private static func formatISODate(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    let year = components.year ?? 0
    let month = components.month ?? 1
    let day = components.day ?? 1
    return String(format: "%04d-%02d-%02d", locale: Constants.posixLocale, year, month, day)
  }

  private static func formatAltitude(meters: Double, locale: Locale) -> String {
    if locale.measurementSystem == .metric {
      return "\(Int(meters.rounded())) m"
    }
    let feet = Measurement(value: meters, unit: UnitLength.meters).converted(to: .feet).value
    return "\(Int(feet.rounded())) ft"
  }

  private static func formatSNR(_ snr: Double) -> String {
    let rounded = (snr * Constants.snrScale).rounded() / Constants.snrScale
    if rounded == 0 {
      return "0.0 dB"
    }
    let sign = rounded > 0 ? "+" : ""
    return "\(sign)\(String(format: "%.1f", locale: Constants.posixLocale, rounded)) dB"
  }
}
