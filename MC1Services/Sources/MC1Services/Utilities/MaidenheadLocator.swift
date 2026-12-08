import Foundation

public enum MaidenheadLocator {
  private static let minLatitude = -90.0
  private static let maxLatitude = 90.0
  private static let minLongitude = -180.0
  private static let maxLongitude = 180.0
  private static let fieldLongitudeSpan = 20.0
  private static let fieldLatitudeSpan = 10.0
  private static let squareLongitudeSpan = 2.0
  private static let squareLatitudeSpan = 1.0
  private static let subsquareLongitudeSpan = 5.0 / 60.0
  private static let subsquareLatitudeSpan = 2.5 / 60.0
  private static let longitudeTicksPerDegree = 12.0
  private static let latitudeTicksPerDegree = 24.0
  private static let subsquaresPerField = 240
  private static let subsquaresPerSquare = 24
  private static let maxSubsquareTick = 4319
  private static let fieldCount = 18
  private static let squareCount = 10
  private static let asciiUppercaseA: UInt8 = 65
  private static let asciiLowercaseA: UInt8 = 97
  /// Absorbs Double rounding on exact subsquare edges while staying far below 1e-6 wire steps.
  private static let tickEpsilon = 1e-11

  public enum Precision: Int, Sendable, Equatable {
    case field = 2
    case square = 4
    case subsquare = 6

    public var longitudeDegrees: Double {
      switch self {
      case .field: fieldLongitudeSpan
      case .square: squareLongitudeSpan
      case .subsquare: subsquareLongitudeSpan
      }
    }

    public var latitudeDegrees: Double {
      switch self {
      case .field: fieldLatitudeSpan
      case .square: squareLatitudeSpan
      case .subsquare: subsquareLatitudeSpan
      }
    }

    public var axisCellCount: Int {
      switch self {
      case .field: fieldCount
      case .square: fieldCount * squareCount
      case .subsquare: fieldCount * squareCount * subsquaresPerSquare
      }
    }

    public static let attemptOrder: [Precision] = [.subsquare, .square, .field]
  }

  public static func encode(latitude: Double, longitude: Double, precision: Precision) -> String? {
    guard latitude.isFinite, longitude.isFinite else { return nil }
    guard (minLatitude...maxLatitude).contains(latitude),
          (minLongitude...maxLongitude).contains(longitude) else { return nil }

    let normalizedLon = longitude == maxLongitude ? minLongitude : longitude
    let lonTick = min(
      maxSubsquareTick,
      max(0, Int(floor((normalizedLon - minLongitude) * longitudeTicksPerDegree + tickEpsilon)))
    )
    let latTick = min(
      maxSubsquareTick,
      max(0, Int(floor((latitude - minLatitude) * latitudeTicksPerDegree + tickEpsilon)))
    )

    let fieldLon = lonTick / subsquaresPerField
    let fieldLat = latTick / subsquaresPerField
    guard let lonLetter = fieldLetter(fieldLon), let latLetter = fieldLetter(fieldLat) else { return nil }

    var name = String(lonLetter)
    name.append(latLetter)
    guard precision != .field else { return name }

    let lonRem = lonTick % subsquaresPerField
    let latRem = latTick % subsquaresPerField
    name.append(String(lonRem / subsquaresPerSquare))
    name.append(String(latRem / subsquaresPerSquare))
    guard precision != .square else { return name }

    guard let subLonLetter = subsquareLetter(lonRem % subsquaresPerSquare),
          let subLatLetter = subsquareLetter(latRem % subsquaresPerSquare) else { return nil }
    name.append(subLonLetter)
    name.append(subLatLetter)
    return name
  }

  private static func fieldLetter(_ index: Int) -> Character? {
    guard (0..<fieldCount).contains(index),
          let scalar = UnicodeScalar(UInt32(asciiUppercaseA) + UInt32(index)) else { return nil }
    return Character(scalar)
  }

  private static func subsquareLetter(_ index: Int) -> Character? {
    guard (0..<subsquaresPerSquare).contains(index),
          let scalar = UnicodeScalar(UInt32(asciiLowercaseA) + UInt32(index)) else { return nil }
    return Character(scalar)
  }
}
