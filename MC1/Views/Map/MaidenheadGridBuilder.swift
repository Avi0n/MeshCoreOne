import Foundation
import MC1Services

enum MaidenheadGridBuilder {
  static let maxLabelCount = 400
  static let subsquareSlotWidth = 48.0
  static let squareSlotWidth = 32.0
  static let fieldSlotWidth = 20.0
  static let slotHeight = 18.0

  private static let minLatitude = -90.0
  private static let maxLatitude = 90.0
  private static let minLongitude = -180.0
  private static let maxLongitude = 180.0
  private static let fullLongitudeSpan = 360.0
  private static let indexEpsilon = 1e-8
  private static let strideEpsilon = 1e-9
  private static let meridianEpsilon = 1e-9

  static func longitudeRanges(west: Double, east: Double) -> [MaidenheadGrid.LongitudeRange]? {
    guard west.isFinite, east.isFinite else { return nil }
    var east = east
    var span = east - west
    if span == 0 { return nil }
    if span < 0 {
      span += fullLongitudeSpan
      east += fullLongitudeSpan
      if span < 0 { return nil }
    }
    if span >= fullLongitudeSpan {
      return [MaidenheadGrid.LongitudeRange(west: minLongitude, east: maxLongitude)]
    }

    var west = west
    let shifts = floor((west - minLongitude) / fullLongitudeSpan)
    west -= shifts * fullLongitudeSpan
    east -= shifts * fullLongitudeSpan
    if east <= maxLongitude {
      return [MaidenheadGrid.LongitudeRange(west: west, east: east)]
    }
    return [
      MaidenheadGrid.LongitudeRange(west: west, east: maxLongitude),
      MaidenheadGrid.LongitudeRange(west: minLongitude, east: east - fullLongitudeSpan),
    ]
  }

  static func build(
    south: Double,
    north: Double,
    west: Double,
    east: Double,
    pointsPerLongitudeDegree: Double,
    pointsPerLatitudeDegree: Double
  ) -> MaidenheadGrid {
    guard south.isFinite, north.isFinite, west.isFinite, east.isFinite, south < north,
          let ranges = longitudeRanges(west: west, east: east) else {
      return .empty
    }

    for precision in MaidenheadLocator.Precision.attemptOrder {
      let candidate = block(precision: precision, south: south, north: north, ranges: ranges)
      let fits = candidate.cellCount > 0 && candidate.cellCount <= maxLabelCount
      let fieldAlwaysFits = precision == .field && candidate.cellCount > 0
      if fits || fieldAlwaysFits {
        return geometry(
          candidate,
          precision: precision,
          pointsPerLongitudeDegree: pointsPerLongitudeDegree,
          pointsPerLatitudeDegree: pointsPerLatitudeDegree
        )
      }
    }
    return .empty
  }

  static func shouldReplaceShape(
    previous: MaidenheadGrid,
    next: MaidenheadGrid,
    south: Double,
    north: Double,
    west: Double,
    east: Double
  ) -> Bool {
    guard !next.isEmpty else { return false }
    guard
      previous.precision == next.precision,
      previous.columnStride == next.columnStride,
      previous.rowStride == next.rowStride,
      south >= previous.coveredSouth,
      north <= previous.coveredNorth,
      let visible = longitudeRanges(west: west, east: east),
      visible.count == previous.coveredLongitudeRanges.count
    else { return true }

    for (seen, covered) in zip(visible, previous.coveredLongitudeRanges) {
      if seen.west < covered.west || seen.east > covered.east { return true }
    }
    return false
  }

  private struct CellBlock {
    var rowStart: Int
    var rowEnd: Int
    var columns: [Range<Int>]

    var cellCount: Int {
      let rows = rowEnd - rowStart
      return columns.reduce(0) { $0 + rows * $1.count }
    }
  }

  private static func block(
    precision: MaidenheadLocator.Precision,
    south: Double,
    north: Double,
    ranges: [MaidenheadGrid.LongitudeRange]
  ) -> CellBlock {
    let latStep = precision.latitudeDegrees
    let lonStep = precision.longitudeDegrees
    let axisCount = precision.axisCellCount
    let paddedSouth = max(minLatitude, south - latStep)
    let paddedNorth = min(maxLatitude, north + latStep)
    let rows = indexRange(min: paddedSouth, max: paddedNorth, origin: minLatitude, step: latStep, axisCount: axisCount)
    var columns: [Range<Int>] = []
    for range in ranges {
      let paddedWest = max(minLongitude, range.west - lonStep)
      let paddedEast = min(maxLongitude, range.east + lonStep)
      columns.append(
        indexRange(min: paddedWest, max: paddedEast, origin: minLongitude, step: lonStep, axisCount: axisCount)
      )
    }
    if columns.count == 2, columns[0].lowerBound <= columns[1].upperBound {
      columns = [0..<axisCount]
    }
    return CellBlock(rowStart: rows.lowerBound, rowEnd: rows.upperBound, columns: columns)
  }

  private static func indexRange(
    min lowerBoundValue: Double,
    max upperBoundValue: Double,
    origin: Double,
    step: Double,
    axisCount: Int
  ) -> Range<Int> {
    let lower = max(0, min(axisCount, Int(floor((lowerBoundValue - origin) / step + indexEpsilon))))
    let upper = max(0, min(axisCount, Int(ceil((upperBoundValue - origin) / step - indexEpsilon))))
    return lower..<max(lower, upper)
  }

  private static func geometry(
    _ candidate: CellBlock,
    precision: MaidenheadLocator.Precision,
    pointsPerLongitudeDegree: Double,
    pointsPerLatitudeDegree: Double
  ) -> MaidenheadGrid {
    let latStep = precision.latitudeDegrees
    let lonStep = precision.longitudeDegrees
    let namesSuppressed = !pointsPerLongitudeDegree.isFinite
      || !pointsPerLatitudeDegree.isFinite
      || pointsPerLongitudeDegree <= 0
      || pointsPerLatitudeDegree <= 0
    let columnStride = namesSuppressed ? 0 : nameStride(
      slot: slotWidth(precision), cellPoints: pointsPerLongitudeDegree * lonStep
    )
    let rowStride = namesSuppressed ? 0 : nameStride(
      slot: slotHeight, cellPoints: pointsPerLatitudeDegree * latStep
    )

    var lines: [MaidenheadGrid.Line] = []
    var labels: [MaidenheadGrid.Label] = []
    var coveredLongitudeRanges: [MaidenheadGrid.LongitudeRange] = []
    var emittedMeridian = false
    let southEdge = minLatitude + Double(candidate.rowStart) * latStep
    let northEdge = minLatitude + Double(candidate.rowEnd) * latStep

    for column in candidate.columns where !column.isEmpty {
      let westEdge = minLongitude + Double(column.lowerBound) * lonStep
      let eastEdge = minLongitude + Double(column.upperBound) * lonStep
      coveredLongitudeRanges.append(.init(west: westEdge, east: eastEdge))

      for index in column.lowerBound...column.upperBound {
        let longitude = minLongitude + Double(index) * lonStep
        if isDateLine(longitude) {
          guard !emittedMeridian else { continue }
          emittedMeridian = true
          lines.append(.init(
            startLatitude: southEdge, startLongitude: minLongitude, endLatitude: northEdge, endLongitude: minLongitude
          ))
        } else {
          lines.append(.init(
            startLatitude: southEdge, startLongitude: longitude, endLatitude: northEdge, endLongitude: longitude
          ))
        }
      }

      for row in candidate.rowStart...candidate.rowEnd {
        let latitude = minLatitude + Double(row) * latStep
        lines.append(.init(
          startLatitude: latitude, startLongitude: westEdge, endLatitude: latitude, endLongitude: eastEdge
        ))
      }

      guard columnStride > 0, rowStride > 0 else { continue }
      for col in column where col.isMultiple(of: columnStride) {
        for row in candidate.rowStart..<candidate.rowEnd where row.isMultiple(of: rowStride) {
          let latitude = minLatitude + (Double(row) + 0.5) * latStep
          let longitude = minLongitude + (Double(col) + 0.5) * lonStep
          guard let text = MaidenheadLocator.encode(
            latitude: latitude, longitude: longitude, precision: precision
          ) else { continue }
          labels.append(.init(latitude: latitude, longitude: longitude, text: text))
        }
      }
    }

    return MaidenheadGrid(
      precision: precision,
      lines: lines,
      labels: labels,
      coveredSouth: southEdge,
      coveredNorth: northEdge,
      coveredLongitudeRanges: coveredLongitudeRanges,
      columnStride: columnStride,
      rowStride: rowStride
    )
  }

  private static func slotWidth(_ precision: MaidenheadLocator.Precision) -> Double {
    switch precision {
    case .subsquare: subsquareSlotWidth
    case .square: squareSlotWidth
    case .field: fieldSlotWidth
    }
  }

  private static func nameStride(slot: Double, cellPoints: Double) -> Int {
    guard cellPoints.isFinite, cellPoints > 0 else { return 0 }
    return max(1, Int(ceil(slot / cellPoints - strideEpsilon)))
  }

  private static func isDateLine(_ longitude: Double) -> Bool {
    abs(abs(longitude) - maxLongitude) < meridianEpsilon
  }
}
