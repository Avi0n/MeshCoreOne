@testable import MC1
import MC1Services
import Testing

@Suite("Maidenhead grid builder")
struct MaidenheadGridBuilderTests {
  private func buildGrid(
    _ south: Double,
    _ north: Double,
    _ west: Double,
    _ east: Double,
    width: Double = 4000,
    height: Double = 4000
  ) -> MaidenheadGrid? {
    let scale = scale(south, north, west, east, width: width, height: height)
    return MaidenheadGridBuilder.build(
      south: south,
      north: north,
      west: west,
      east: east,
      pointsPerLongitudeDegree: scale.perLon,
      pointsPerLatitudeDegree: scale.perLat
    )
  }

  private func grid(
    _ south: Double,
    _ north: Double,
    _ west: Double,
    _ east: Double,
    width: Double = 4000,
    height: Double = 4000
  ) throws -> MaidenheadGrid {
    try #require(buildGrid(south, north, west, east, width: width, height: height))
  }

  private func updateGrid(
    previous: MaidenheadGrid?,
    _ south: Double,
    _ north: Double,
    _ west: Double,
    _ east: Double,
    width: Double = 4000,
    height: Double = 4000
  ) -> MaidenheadGridBuilder.Update {
    let scale = scale(south, north, west, east, width: width, height: height)
    return MaidenheadGridBuilder.update(
      previous: previous,
      south: south,
      north: north,
      west: west,
      east: east,
      pointsPerLongitudeDegree: scale.perLon,
      pointsPerLatitudeDegree: scale.perLat
    )
  }

  private func scale(
    _ south: Double,
    _ north: Double,
    _ west: Double,
    _ east: Double,
    width: Double,
    height: Double
  ) -> (perLon: Double, perLat: Double) {
    let lonSpan = MaidenheadGridBuilder.longitudeRanges(west: west, east: east)?
      .reduce(0.0) { $0 + ($1.east - $1.west) } ?? 0
    let latSpan = north - south
    let ptsPerLon = width > 0 && lonSpan > 0 ? width / lonSpan : 0
    let ptsPerLat = height > 0 && latSpan > 0 ? height / latSpan : 0
    return (ptsPerLon, ptsPerLat)
  }

  private func expectLabelsMatchEncode(_ grid: MaidenheadGrid) {
    for label in grid.labels {
      #expect(
        MaidenheadLocator.encode(
          latitude: label.latitude, longitude: label.longitude, precision: grid.precision
        ) == label.text
      )
    }
  }

  private func expectUniqueLinesAndLabels(_ grid: MaidenheadGrid) {
    var lines: Set<String> = []
    for line in grid.lines {
      let key = String(
        format: "%.8f,%.8f,%.8f,%.8f",
        line.startLatitude,
        line.startLongitude,
        line.endLatitude,
        line.endLongitude
      )
      #expect(lines.insert(key).inserted)
    }
    var labels: Set<String> = []
    for label in grid.labels {
      let key = String(format: "%.8f,%.8f,", label.latitude, label.longitude) + label.text
      #expect(labels.insert(key).inserted)
    }
  }

  private func expectNoSegmentCrossesDateLine(_ grid: MaidenheadGrid) {
    for line in grid.lines {
      let west = min(line.startLongitude, line.endLongitude)
      let east = max(line.startLongitude, line.endLongitude)
      #expect(!(west < 0 && east > 0))
    }
  }

  @Test
  func `Pacific Northwest uses four characters`() throws {
    let grid = try grid(45, 51, -125, -117)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 56)
    #expect(grid.lines.count == 17)
    #expect(grid.labelStride == .init(column: 1, row: 1))
    #expect(grid.coveredSouth == 44)
    #expect(grid.coveredNorth == 52)
    #expect(grid.coveredLongitudeRanges == [.init(west: -128, east: -114)])
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `city view uses six characters`() throws {
    let grid = try grid(47.5, 47.75, -122.5, -122.25)
    #expect(grid.precision == .subsquare)
    #expect(grid.labels.count == 40)
    #expect(grid.lines.count == 15)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `narrow city view strides labels on global indices`() throws {
    let first = try grid(47.5, 47.75, -122.5, -122.25, width: 100, height: 200)
    #expect(first.precision == .subsquare)
    #expect(first.labelStride == .init(column: 2, row: 1))
    #expect(first.labels.count == 16)
    #expect(first.lines.count == 15)
    expectLabelsMatchEncode(first)

    let step = MaidenheadLocator.Precision.subsquare.longitudeDegrees
    let shifted = try grid(47.5, 47.75, -122.5 + step, -122.25 + step, width: 100, height: 200)
    #expect(shifted.labelStride?.column == 2)
    let firstNames = Set(first.labels.map(\.text))
    let shiftedNames = Set(shifted.labels.map(\.text))
    #expect(firstNames.intersection(shiftedNames).count == 16)
  }

  @Test
  func `a non-positive scale keeps the lines and drops the names`() throws {
    let grid = try grid(47.5, 47.75, -122.5, -122.25, width: 0, height: 200)
    #expect(grid.precision == .subsquare)
    #expect(grid.lines.count == 15)
    #expect(grid.labels.isEmpty)
    #expect(grid.labelStride == nil)
  }

  @Test
  func `continent view uses the two-letter field`() throws {
    let grid = try grid(20, 50, -100, -60)
    #expect(grid.precision == .field)
    #expect(grid.labels.count == 20)
    #expect(grid.lines.count == 11)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `world view fits every field`() throws {
    let grid = try grid(-90, 90, -180, 180)
    #expect(grid.precision == .field)
    #expect(grid.labels.count == 324)
    #expect(grid.lines.count == 37)
    #expect(grid.coveredSouth == -90)
    #expect(grid.coveredNorth == 90)
    #expect(grid.coveredLongitudeRanges == [.init(west: -180, east: 180)])
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `wrapped date line draws both sides`() throws {
    let grid = try grid(45, 51, 170, -170)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 96)
    #expect(grid.lines.count == 31)
    #expect(grid.labels.contains { $0.longitude > 0 })
    #expect(grid.labels.contains { $0.longitude < 0 })
    expectNoSegmentCrossesDateLine(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `unwrapped date line builds a non-nil grid`() throws {
    let grid = try grid(35.68476, 37.78428, -220.24257, -122.41310)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 260)
    #expect(grid.lines.count == 65)
    #expect(grid.labels.contains { $0.longitude > 0 })
    #expect(grid.labels.contains { $0.longitude < 0 })
    expectNoSegmentCrossesDateLine(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `invalid inputs return nil and update reports invalid`() {
    for candidate in [
      buildGrid(.nan, 1, 0, 1),
      buildGrid(1, 1, 0, 1),
      buildGrid(2, 1, 0, 1),
      buildGrid(0, 1, 5, 5),
      buildGrid(0, 1, 400, 0),
      buildGrid(0, 1, .infinity, 10),
    ] {
      #expect(candidate == nil)
    }
    #expect(updateGrid(previous: nil, .nan, 1, 0, 1) == .invalid)
  }

  @Test
  func `non-integer viewport draws full south and west buffer with no blank strip`() throws {
    let first = try grid(45.001, 50.999, -123.99, -117.5)
    #expect(first.precision == .square)
    #expect(first.coveredSouth == 44)
    #expect(first.coveredNorth == 52)
    #expect(first.coveredLongitudeRanges == [.init(west: -126, east: -114)])

    #expect(updateGrid(previous: first, 44.5, 50.5, -125.5, -118.0) == .unchanged)

    guard case let .replace(pannedPast) = updateGrid(previous: first, 43.9, 50.5, -125.5, -118.0) else {
      Issue.record("Expected pad overflow to replace grid")
      return
    }
    #expect(pannedPast.coveredSouth == 42)
  }

  @Test
  func `a stride change replaces the shape`() throws {
    let wide = try grid(45, 51, -125, -117)
    guard case let .replace(narrow) = updateGrid(previous: wide, 45, 51, -125, -117, width: 100, height: 4000) else {
      Issue.record("Expected stride change to replace grid")
      return
    }
    #expect(narrow.labelStride?.column == 2)
    #expect(narrow.precision == wide.precision)
  }

  @Test
  func `a short viewport strides rows and a taller one replaces the shape`() throws {
    let short = try grid(47.5, 47.75, -122.5, -122.25, width: 4000, height: 80)
    #expect(short.precision == .subsquare)
    #expect(short.labelStride == .init(column: 1, row: 2))
    #expect(short.labels.count == 20)
    expectLabelsMatchEncode(short)

    guard case let .replace(tall) = updateGrid(
      previous: short, 47.5, 47.75, -122.5, -122.25, width: 4000, height: 200
    ) else {
      Issue.record("Expected row stride change to replace grid")
      return
    }
    #expect(tall.labelStride?.row == 1)
  }

  @Test
  func `zooming to a finer precision inside the covered bounds replaces the shape`() throws {
    let continent = try grid(20, 50, -100, -60)
    #expect(continent.precision == .field)
    guard case let .replace(city) = updateGrid(previous: continent, 30.1, 30.3, -80.2, -80.0) else {
      Issue.record("Expected precision change to replace grid")
      return
    }
    #expect(city.precision == .subsquare)
    #expect(city.coveredSouth >= continent.coveredSouth)
    #expect(city.coveredNorth <= continent.coveredNorth)
  }

  @Test
  func `north west and east overflow replace the shape`() throws {
    let first = try grid(45, 51, -125, -117)
    if case .replace = updateGrid(previous: first, 45, 52.1, -125, -117) {} else {
      Issue.record("Expected north overflow to replace grid")
    }
    if case .replace = updateGrid(previous: first, 45, 51, -129, -117) {} else {
      Issue.record("Expected west overflow to replace grid")
    }
    if case .replace = updateGrid(previous: first, 45, 51, -125, -113) {} else {
      Issue.record("Expected east overflow to replace grid")
    }
  }

  @Test
  func `a date line viewport replaces the shape only outside both covered ranges`() throws {
    let first = try grid(45, 51, 170, -170)
    #expect(first.coveredLongitudeRanges.count == 2)
    #expect(updateGrid(previous: first, 46, 50, 172, -172) == .unchanged)
    if case .replace = updateGrid(previous: first, 46, 50, 167, -172) {} else {
      Issue.record("Expected west overflow across date line to replace grid")
    }
  }

  @Test
  func `a wide wrapped date line draws each meridian and label once`() throws {
    let grid = try grid(20, 50, 175, 170)
    #expect(grid.precision == .field)
    #expect(grid.coveredLongitudeRanges == [.init(west: -180, east: 180)])
    #expect(grid.labels.count == 90)
    #expect(grid.lines.count == 24)
    expectUniqueLinesAndLabels(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `positive unwrapped longitude past 180 draws both sides of the date line`() throws {
    let grid = try grid(45, 51, 170, 190)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 96)
    #expect(grid.lines.count == 31)
    #expect(grid.labels.contains { $0.longitude > 0 })
    #expect(grid.labels.contains { $0.longitude < 0 })
    expectNoSegmentCrossesDateLine(grid)
    expectUniqueLinesAndLabels(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `an invalid update does not replace a drawn grid`() throws {
    let first = try grid(45, 51, -125, -117)
    #expect(updateGrid(previous: first, .nan, 1, 0, 1) == .invalid)
  }
}
