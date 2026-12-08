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

  var precision: MaidenheadLocator.Precision
  var lines: [Line]
  var labels: [Label]
  var coveredSouth: Double
  var coveredNorth: Double
  var coveredLongitudeRanges: [LongitudeRange]
  var columnStride: Int
  var rowStride: Int

  var isEmpty: Bool {
    lines.isEmpty && labels.isEmpty
  }

  static let empty = MaidenheadGrid(
    precision: .field,
    lines: [],
    labels: [],
    coveredSouth: 0,
    coveredNorth: 0,
    coveredLongitudeRanges: [],
    columnStride: 0,
    rowStride: 0
  )
}
