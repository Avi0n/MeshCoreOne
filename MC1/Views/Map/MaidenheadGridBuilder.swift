import Foundation
import MC1Services

enum MaidenheadGridBuilder {
  enum Update: Equatable, Sendable {
    case unchanged
    case replace(MaidenheadGrid)
    case invalid
  }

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
  ) -> MaidenheadGrid? {
    plan(
      south: south,
      north: north,
      west: west,
      east: east,
      pointsPerLongitudeDegree: pointsPerLongitudeDegree,
      pointsPerLatitudeDegree: pointsPerLatitudeDegree
    )
    .map(materialize)
  }

  static func update(
    previous: MaidenheadGrid?,
    south: Double,
    north: Double,
    west: Double,
    east: Double,
    pointsPerLongitudeDegree: Double,
    pointsPerLatitudeDegree: Double
  ) -> Update {
    guard let plan = plan(
      south: south,
      north: north,
      west: west,
      east: east,
      pointsPerLongitudeDegree: pointsPerLongitudeDegree,
      pointsPerLatitudeDegree: pointsPerLatitudeDegree
    ) else {
      return .invalid
    }
    if let previous,
       previous.precision == plan.precision,
       previous.labelStride == plan.labelStride,
       previous.covers(south: south, north: north, longitudeRanges: plan.visibleRanges) {
      return .unchanged
    }
    return .replace(materialize(plan))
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

  private struct Plan {
    var precision: MaidenheadLocator.Precision
    var block: CellBlock
    var visibleRanges: [MaidenheadGrid.LongitudeRange]
    var labelStride: MaidenheadGrid.LabelStride?
  }

  private static func plan(
    south: Double,
    north: Double,
    west: Double,
    east: Double,
    pointsPerLongitudeDegree: Double,
    pointsPerLatitudeDegree: Double
  ) -> Plan? {
    guard south.isFinite, north.isFinite, west.isFinite, east.isFinite, south < north,
          let visibleRanges = longitudeRanges(west: west, east: east) else {
      return nil
    }

    for precision in MaidenheadLocator.Precision.allCases.reversed() {
      let candidate = block(precision: precision, south: south, north: north, ranges: visibleRanges)
      let fits = candidate.cellCount > 0 && candidate.cellCount <= maxLabelCount
      let fieldAlwaysFits = precision == .field && candidate.cellCount > 0
      if fits || fieldAlwaysFits {
        let labelStride = labelStride(
          precision: precision,
          pointsPerLongitudeDegree: pointsPerLongitudeDegree,
          pointsPerLatitudeDegree: pointsPerLatitudeDegree
        )
        return Plan(
          precision: precision,
          block: candidate,
          visibleRanges: visibleRanges,
          labelStride: labelStride
        )
      }
    }
    return nil
  }

  private static func labelStride(
    precision: MaidenheadLocator.Precision,
    pointsPerLongitudeDegree: Double,
    pointsPerLatitudeDegree: Double
  ) -> MaidenheadGrid.LabelStride? {
    guard pointsPerLongitudeDegree.isFinite,
          pointsPerLatitudeDegree.isFinite,
          pointsPerLongitudeDegree > 0,
          pointsPerLatitudeDegree > 0 else {
      return nil
    }
    let column = nameStride(
      slot: slotWidth(precision),
      cellPoints: pointsPerLongitudeDegree * precision.longitudeDegrees
    )
    let row = nameStride(
      slot: slotHeight,
      cellPoints: pointsPerLatitudeDegree * precision.latitudeDegrees
    )
    guard column > 0, row > 0 else { return nil }
    return MaidenheadGrid.LabelStride(column: column, row: row)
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

  private static func materialize(_ plan: Plan) -> MaidenheadGrid {
    let precision = plan.precision
    let candidate = plan.block
    let latStep = precision.latitudeDegrees
    let lonStep = precision.longitudeDegrees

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

      guard let stride = plan.labelStride else { continue }
      for col in column where col.isMultiple(of: stride.column) {
        for row in candidate.rowStart..<candidate.rowEnd where row.isMultiple(of: stride.row) {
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
      labelStride: plan.labelStride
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
