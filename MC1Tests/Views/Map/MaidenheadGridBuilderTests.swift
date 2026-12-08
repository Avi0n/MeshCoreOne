@testable import MC1
import MC1Services
import Testing

@Suite("Maidenhead grid builder")
struct MaidenheadGridBuilderTests {
  private func grid(
    _ south: Double,
    _ north: Double,
    _ west: Double,
    _ east: Double,
    width: Double = 4000,
    height: Double = 4000
  ) -> MaidenheadGrid {
    let lonSpan = MaidenheadGridBuilder.longitudeRanges(west: west, east: east)?
      .reduce(0.0) { $0 + ($1.east - $1.west) } ?? 0
    let latSpan = north - south
    let ptsPerLon = width > 0 && lonSpan > 0 ? width / lonSpan : 0
    let ptsPerLat = height > 0 && latSpan > 0 ? height / latSpan : 0
    return MaidenheadGridBuilder.build(
      south: south,
      north: north,
      west: west,
      east: east,
      pointsPerLongitudeDegree: ptsPerLon,
      pointsPerLatitudeDegree: ptsPerLat
    )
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
  func `Pacific Northwest uses four characters`() {
    let grid = grid(45, 51, -125, -117)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 56)
    #expect(grid.lines.count == 17)
    #expect(grid.columnStride == 1)
    #expect(grid.rowStride == 1)
    #expect(grid.coveredSouth == 44)
    #expect(grid.coveredNorth == 52)
    #expect(grid.coveredLongitudeRanges == [.init(west: -128, east: -114)])
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `city view uses six characters`() {
    let grid = grid(47.5, 47.75, -122.5, -122.25)
    #expect(grid.precision == .subsquare)
    #expect(grid.labels.count == 40)
    #expect(grid.lines.count == 15)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `narrow city view strides labels on global indices`() {
    let first = grid(47.5, 47.75, -122.5, -122.25, width: 100, height: 200)
    #expect(first.precision == .subsquare)
    #expect(first.columnStride == 2)
    #expect(first.rowStride == 1)
    #expect(first.labels.count == 16)
    #expect(first.lines.count == 15)
    expectLabelsMatchEncode(first)

    let step = MaidenheadLocator.Precision.subsquare.longitudeDegrees
    let shifted = grid(47.5, 47.75, -122.5 + step, -122.25 + step, width: 100, height: 200)
    #expect(shifted.columnStride == 2)
    let firstNames = Set(first.labels.map(\.text))
    let shiftedNames = Set(shifted.labels.map(\.text))
    #expect(firstNames.intersection(shiftedNames).count == 16)
  }

  @Test
  func `a non-positive scale keeps the lines and drops the names`() {
    let grid = grid(47.5, 47.75, -122.5, -122.25, width: 0, height: 200)
    #expect(grid.precision == .subsquare)
    #expect(grid.lines.count == 15)
    #expect(grid.labels.isEmpty)
    #expect(grid.columnStride == 0)
    #expect(grid.rowStride == 0)
  }

  @Test
  func `continent view uses the two-letter field`() {
    let grid = grid(20, 50, -100, -60)
    #expect(grid.precision == .field)
    #expect(grid.labels.count == 20)
    #expect(grid.lines.count == 11)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `world view fits every field`() {
    let grid = grid(-90, 90, -180, 180)
    #expect(grid.precision == .field)
    #expect(grid.labels.count == 324)
    #expect(grid.lines.count == 37)
    #expect(grid.coveredSouth == -90)
    #expect(grid.coveredNorth == 90)
    #expect(grid.coveredLongitudeRanges == [.init(west: -180, east: 180)])
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `wrapped date line draws both sides`() {
    let grid = grid(45, 51, 170, -170)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 96)
    #expect(grid.lines.count == 31)
    #expect(grid.labels.contains { $0.longitude > 0 })
    #expect(grid.labels.contains { $0.longitude < 0 })
    expectNoSegmentCrossesDateLine(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `unwrapped date line is not an empty grid`() {
    let grid = grid(35.68476, 37.78428, -220.24257, -122.41310)
    #expect(!grid.isEmpty)
    #expect(grid.precision == .square)
    #expect(grid.labels.count == 260)
    #expect(grid.lines.count == 65)
    #expect(grid.labels.contains { $0.longitude > 0 })
    #expect(grid.labels.contains { $0.longitude < 0 })
    expectNoSegmentCrossesDateLine(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `empty inputs have no lines and no labels`() {
    for grid in [
      grid(.nan, 1, 0, 1),
      grid(1, 1, 0, 1),
      grid(2, 1, 0, 1),
      grid(0, 1, 5, 5),
      grid(0, 1, 400, 0),
      grid(0, 1, .infinity, 10),
    ] {
      #expect(grid.isEmpty)
      #expect(grid.precision == .field)
      #expect(grid.lines.isEmpty)
      #expect(grid.labels.isEmpty)
    }
  }

  @Test
  func `non-integer viewport draws full south and west buffer with no blank strip`() {
    let first = grid(45.001, 50.999, -123.99, -117.5)
    #expect(first.precision == .square)
    #expect(first.coveredSouth == 44)
    #expect(first.coveredNorth == 52)
    #expect(first.coveredLongitudeRanges == [.init(west: -126, east: -114)])

    let pannedInside = grid(44.5, 50.5, -125.5, -118.0)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: pannedInside, south: 44.5, north: 50.5, west: -125.5, east: -118.0
      ) == false
    )

    let pannedPast = grid(43.9, 50.5, -125.5, -118.0)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: pannedPast, south: 43.9, north: 50.5, west: -125.5, east: -118.0
      ) == true
    )
  }

  @Test
  func `a stride change replaces the shape`() {
    let wide = grid(45, 51, -125, -117)
    let narrow = grid(45, 51, -125, -117, width: 100, height: 4000)
    #expect(narrow.columnStride == 2)
    #expect(narrow.precision == wide.precision)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: wide, next: narrow, south: 45, north: 51, west: -125, east: -117
      ) == true
    )
  }

  @Test
  func `a short viewport strides rows and a taller one replaces the shape`() {
    let short = grid(47.5, 47.75, -122.5, -122.25, width: 4000, height: 80)
    #expect(short.precision == .subsquare)
    #expect(short.rowStride == 2)
    #expect(short.columnStride == 1)
    #expect(short.labels.count == 20)
    expectLabelsMatchEncode(short)

    let tall = grid(47.5, 47.75, -122.5, -122.25, width: 4000, height: 200)
    #expect(tall.rowStride == 1)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: short, next: tall, south: 47.5, north: 47.75, west: -122.5, east: -122.25
      ) == true
    )
  }

  @Test
  func `zooming to a finer precision inside the covered bounds replaces the shape`() {
    let continent = grid(20, 50, -100, -60)
    #expect(continent.precision == .field)
    let city = grid(30.1, 30.3, -80.2, -80.0)
    #expect(city.precision == .subsquare)
    #expect(city.coveredSouth >= continent.coveredSouth)
    #expect(city.coveredNorth <= continent.coveredNorth)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: continent, next: city, south: 30.1, north: 30.3, west: -80.2, east: -80.0
      ) == true
    )
  }

  @Test
  func `north west and east overflow replace the shape`() {
    let first = grid(45, 51, -125, -117)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: grid(45, 52.1, -125, -117), south: 45, north: 52.1, west: -125, east: -117
      ) == true
    )
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: grid(45, 51, -129, -117), south: 45, north: 51, west: -129, east: -117
      ) == true
    )
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: grid(45, 51, -125, -113), south: 45, north: 51, west: -125, east: -113
      ) == true
    )
  }

  @Test
  func `a date line viewport replaces the shape only outside both covered ranges`() {
    let first = grid(45, 51, 170, -170)
    #expect(first.coveredLongitudeRanges.count == 2)
    let inside = grid(46, 50, 172, -172)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: inside, south: 46, north: 50, west: 172, east: -172
      ) == false
    )
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first,
        next: grid(46, 50, 167, -172),
        south: 46,
        north: 50,
        west: 167,
        east: -172
      ) == true
    )
  }

  @Test
  func `a wide wrapped date line draws each meridian and label once`() {
    let grid = grid(20, 50, 175, 170)
    #expect(grid.precision == .field)
    #expect(grid.coveredLongitudeRanges == [.init(west: -180, east: 180)])
    #expect(grid.labels.count == 90)
    #expect(grid.lines.count == 24)
    expectUniqueLinesAndLabels(grid)
    expectLabelsMatchEncode(grid)
  }

  @Test
  func `positive unwrapped longitude past 180 draws both sides of the date line`() {
    let grid = grid(45, 51, 170, 190)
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
  func `an empty build does not replace a drawn grid`() {
    let first = grid(45, 51, -125, -117)
    #expect(
      MaidenheadGridBuilder.shouldReplaceShape(
        previous: first, next: .empty, south: .nan, north: 1, west: 0, east: 1
      ) == false
    )
  }
}
