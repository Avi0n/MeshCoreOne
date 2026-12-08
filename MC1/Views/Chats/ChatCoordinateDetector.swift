import CoreLocation
import Foundation

/// Single source of truth for chat coordinate detection across `MessageLinkTokenizer` and map previews.
/// The `-90...90` / `-180...180` clamp is the sole validity gate before snapshotter and `navigateToMap`.
enum ChatCoordinateDetector {
  struct Match {
    let range: Range<String.Index>
    let coordinate: CLLocationCoordinate2D
  }

  private static let latitudeRange = -90.0...90.0
  private static let longitudeRange = -180.0...180.0
  private static let southMarker = "S"
  private static let westMarker = "W"

  // swiftlint:disable force_try
  private static let coordinateRegex = try! NSRegularExpression(
    pattern: #"(?<![\w.])(-?\d{1,3}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)(?!\.\d)(?!\w)(?!\h*°)"#
  )

  private static let cardinalCoordinateRegex = try! NSRegularExpression(
    pattern: #"(?<![\w.+-])(\d{1,3}(?:\.\d+)?)°\h*([NSns])\s*,\s*(\d{1,3}(?:\.\d+)?)°\h*([EWew])(?!\w)"#
  )
  // swiftlint:enable force_try

  static func matches(in text: String) -> [Match] {
    guard text.contains(",") else { return [] }
    let nsRange = NSRange(text.startIndex..., in: text)
    var results = signedMatches(in: text, nsRange: nsRange)
    if text.contains("°") {
      results.append(contentsOf: cardinalMatches(in: text, nsRange: nsRange))
      results.sort { $0.range.lowerBound < $1.range.lowerBound }
    }
    return results
  }

  private static func signedMatches(in text: String, nsRange: NSRange) -> [Match] {
    var results: [Match] = []
    for match in coordinateRegex.matches(in: text, range: nsRange) {
      guard match.numberOfRanges == 3,
            let fullRange = Range(match.range, in: text),
            let latRange = Range(match.range(at: 1), in: text),
            let lonRange = Range(match.range(at: 2), in: text),
            let latitude = Double(String(text[latRange])),
            let longitude = Double(String(text[lonRange])),
            latitudeRange.contains(latitude),
            longitudeRange.contains(longitude) else { continue }

      // Decimal-list guard: a third comma-number following the pair means this
      // is a numeric list (`1.0, 2.0, 3.0`), not a coordinate. Skip it.
      let tail = text[fullRange.upperBound...]
      if tail.range(of: #"\s*,\s*-?\d"#, options: [.regularExpression, .anchored]) != nil {
        continue
      }

      results.append(Match(
        range: fullRange,
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
      ))
    }
    return results
  }

  private static func cardinalMatches(in text: String, nsRange: NSRange) -> [Match] {
    var results: [Match] = []
    for match in cardinalCoordinateRegex.matches(in: text, range: nsRange) {
      guard match.numberOfRanges == 5,
            let fullRange = Range(match.range, in: text),
            let latRange = Range(match.range(at: 1), in: text),
            let latHemisphereRange = Range(match.range(at: 2), in: text),
            let lonRange = Range(match.range(at: 3), in: text),
            let lonHemisphereRange = Range(match.range(at: 4), in: text),
            let rawLatitude = Double(String(text[latRange])),
            let rawLongitude = Double(String(text[lonRange])) else { continue }

      let latitude = applyHemisphere(
        rawLatitude,
        hemisphere: text[latHemisphereRange],
        negativeMarker: southMarker
      )
      let longitude = applyHemisphere(
        rawLongitude,
        hemisphere: text[lonHemisphereRange],
        negativeMarker: westMarker
      )
      guard latitudeRange.contains(latitude),
            longitudeRange.contains(longitude) else { continue }

      results.append(Match(
        range: fullRange,
        coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
      ))
    }
    return results
  }

  private static func applyHemisphere(
    _ magnitude: Double,
    hemisphere: Substring,
    negativeMarker: String
  ) -> Double {
    guard magnitude != 0 else { return 0 }
    if hemisphere.caseInsensitiveCompare(negativeMarker) == .orderedSame {
      return -magnitude
    }
    return magnitude
  }

  static func firstCoordinate(in text: String) -> CLLocationCoordinate2D? {
    matches(in: text).first?.coordinate
  }
}
