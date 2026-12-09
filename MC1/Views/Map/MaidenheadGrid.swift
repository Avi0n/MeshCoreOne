import Foundation
import MC1Services

struct MaidenheadGrid: Equatable, Sendable {
  struct Line: Equatable, Sendable {
    var startLatitude: Double
    var startLongitude: Double
    var endLatitude: Double
    var endLongitude: Double
  }

  struct Label: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var text: String
  }

  struct LongitudeRange: Equatable, Sendable {
    var west: Double
    var east: Double
  }

  struct LabelStride: Equatable, Sendable {
    var column: Int
    var row: Int
  }

  var precision: MaidenheadLocator.Precision
  var lines: [Line]
  var labels: [Label]
  var coveredSouth: Double
  var coveredNorth: Double
  var coveredLongitudeRanges: [LongitudeRange]
  var labelStride: LabelStride?

  func covers(south: Double, north: Double, longitudeRanges: [LongitudeRange]) -> Bool {
    guard south >= coveredSouth,
          north <= coveredNorth,
          longitudeRanges.count == coveredLongitudeRanges.count else {
      return false
    }
    for (seen, covered) in zip(longitudeRanges, coveredLongitudeRanges) {
      if seen.west < covered.west || seen.east > covered.east { return false }
    }
    return true
  }
}
