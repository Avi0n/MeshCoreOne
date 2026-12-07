import CoreLocation
import MapKit
@testable import MC1
import Testing

@Suite("MapCameraFit and BoundingRegion")
struct MapCameraFitTests {
  private static let sanFrancisco = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
  private static let london = CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278)
  private static let seattle = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
  private static let newYork = CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
  private static let antarctica = CLLocationCoordinate2D(latitude: -75.0, longitude: 0.0)
  private static let tokyo = CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503)
  private static let paris = CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522)

  private static func covers(_ region: MKCoordinateRegion, _ coordinate: CLLocationCoordinate2D) -> Bool {
    let latDiff = abs(coordinate.latitude - region.center.latitude)
    var lonDiff = abs(coordinate.longitude - region.center.longitude)
      .truncatingRemainder(dividingBy: 360.0)
    if lonDiff > 180.0 {
      lonDiff = 360.0 - lonDiff
    }
    return latDiff <= region.span.latitudeDelta / 2 + 1e-9
      && lonDiff <= region.span.longitudeDelta / 2 + 1e-9
  }

  private static func offsetNorth(from origin: CLLocationCoordinate2D, kilometers: Double) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(
      latitude: origin.latitude + kilometers / 111.195,
      longitude: origin.longitude
    )
  }

  // MARK: - Antimeridian & Poles

  @Test
  func `boundingRegion frames across antimeridian with shortest arc`() throws {
    let westOfDateLine = CLLocationCoordinate2D(latitude: -16.5, longitude: 179.5)
    let eastOfDateLine = CLLocationCoordinate2D(latitude: -16.8, longitude: -179.5)

    let region = try #require([westOfDateLine, eastOfDateLine].boundingRegion())

    #expect(CLLocationCoordinate2DIsValid(region.center))
    #expect(abs(region.center.longitude) <= 180.0)
    #expect(region.span.longitudeDelta < 2.0)
    #expect(Self.covers(region, westOfDateLine))
    #expect(Self.covers(region, eastOfDateLine))
  }

  @Test
  func `boundingRegion matches standard min max away from antimeridian`() throws {
    let sw = CLLocationCoordinate2D(latitude: 37.0, longitude: -122.0)
    let ne = CLLocationCoordinate2D(latitude: 38.0, longitude: -121.0)

    let region = try #require([sw, ne].boundingRegion())

    #expect(abs(region.center.latitude - 37.5) < 1e-6)
    #expect(abs(region.center.longitude - -121.5) < 1e-6)
    #expect(abs(region.span.latitudeDelta - 1.5) < 1e-6)
    #expect(abs(region.span.longitudeDelta - 1.5) < 1e-6)
  }

  @Test(arguments: [90.0, -90.0])
  func `boundingRegion preserves positive latitude span at poles`(poleLatitude: Double) throws {
    let pole = CLLocationCoordinate2D(latitude: poleLatitude, longitude: 0)

    let region = try #require([pole].boundingRegion())

    #expect(CLLocationCoordinate2DIsValid(region.center))
    #expect(region.span.latitudeDelta >= 0.01)
  }

  @Test
  func `boundingRegion filters invalid coordinates and returns nil when none are valid`() {
    let invalid = CLLocationCoordinate2D(latitude: 95.0, longitude: 200.0)
    #expect([invalid].boundingRegion() == nil)
    #expect([invalid, Self.sanFrancisco].boundingRegion() != nil)
  }

  // MARK: - Anchored & Scope Radius

  @Test
  func `anchored fit rejects single distant troll even with one real node`() throws {
    let nearby = Self.offsetNorth(from: Self.sanFrancisco, kilometers: 10)
    let result = try #require(MapCameraFit.fit(
      [nearby, Self.antarctica],
      anchor: .soft(Self.sanFrancisco, includeInRegion: false)
    ))

    #expect(result.excludedCount == 1)
    #expect(Self.covers(result.region, nearby))
    #expect(!Self.covers(result.region, Self.antarctica))
    #expect(Self.covers(result.fullRegion, Self.antarctica))
  }

  @Test
  func `adaptive fence keeps 150 km mountain repeater in tight city mesh and rejects troll`() throws {
    let tightNodes = (0..<10).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 0.2)
    }
    let mountainRepeater = Self.offsetNorth(from: Self.sanFrancisco, kilometers: 150)

    let result = try #require(MapCameraFit.fit(
      tightNodes + [mountainRepeater, Self.tokyo],
      anchor: .soft(Self.sanFrancisco, includeInRegion: false)
    ))

    #expect(result.excludedCount == 1)
    #expect(Self.covers(result.region, mountainRepeater))
    #expect(!Self.covers(result.region, Self.tokyo))
  }

  @Test
  func `mesh scope keeps multi-hop regional nodes despite dense local cluster and rejects global outlier`() throws {
    let cityNodes = (0..<20).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index))
    }
    let regionalNodes = [350.0, 800.0, 1500.0].map { kilometers in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: kilometers)
    }

    let baseline = try #require(MapCameraFit.fit(
      cityNodes + regionalNodes + [Self.tokyo],
      anchor: .soft(Self.sanFrancisco, includeInRegion: false)
    ))

    #expect(baseline.excludedCount == 1)
    for node in regionalNodes {
      #expect(Self.covers(baseline.region, node))
    }
    #expect(!Self.covers(baseline.region, Self.tokyo))

    let denseLocal = (0..<100).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 0.05)
    }
    let withDenseLocal = try #require(MapCameraFit.fit(
      denseLocal + cityNodes + regionalNodes + [Self.tokyo],
      anchor: .soft(Self.sanFrancisco, includeInRegion: false)
    ))

    #expect(withDenseLocal.excludedCount == 1)
    for node in regionalNodes {
      #expect(Self.covers(withDenseLocal.region, node))
    }
    #expect(!Self.covers(withDenseLocal.region, Self.tokyo))
  }

  @Test
  func `directNeighbor scope excludes 700 km pin while mesh scope keeps it`() throws {
    let mountainNeighbor = Self.offsetNorth(from: Self.sanFrancisco, kilometers: 400)
    let distantNode = Self.offsetNorth(from: Self.sanFrancisco, kilometers: 700)

    let directFit = try #require(MapCameraFit.fit(
      [mountainNeighbor, distantNode],
      anchor: .pinned(Self.sanFrancisco),
      scope: .directNeighbor
    ))

    #expect(directFit.excludedCount == 1)
    #expect(Self.covers(directFit.region, mountainNeighbor))
    #expect(!Self.covers(directFit.region, distantNode))
    #expect(Self.covers(directFit.fullRegion, distantNode))

    let meshFit = try #require(MapCameraFit.fit(
      [mountainNeighbor, distantNode],
      anchor: .pinned(Self.sanFrancisco),
      scope: .mesh
    ))

    #expect(meshFit.excludedCount == 0)
    #expect(Self.covers(meshFit.region, distantNode))
  }

  @Test
  func `adaptive fence keeps 280 km wide regional mesh and rejects global troll`() throws {
    let regionalNodes = (1...20).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 14.0)
    }

    let result = try #require(MapCameraFit.fit(
      regionalNodes + [Self.london],
      anchor: .soft(Self.sanFrancisco, includeInRegion: false)
    ))

    #expect(result.excludedCount == 1)
    for node in regionalNodes {
      #expect(Self.covers(result.region, node))
    }
    #expect(!Self.covers(result.region, Self.london))
  }

  // MARK: - Soft Fallback & Pinned Anchor

  @Test(arguments: [false, true])
  func `soft remote cluster fallback frames remote mesh without dragging distant anchor`(
    includeInRegion: Bool
  ) throws {
    let sfNodes = (0..<20).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 0.5)
    }

    let result = try #require(MapCameraFit.fit(
      sfNodes,
      anchor: .soft(Self.london, includeInRegion: includeInRegion)
    ))

    #expect(result.excludedCount == 0)
    #expect(result.region.span.longitudeDelta < 5.0)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(!Self.covers(result.region, Self.london))
    if includeInRegion {
      #expect(Self.covers(result.fullRegion, Self.london))
      #expect(Self.covers(result.fullRegion, Self.sanFrancisco))
    }
  }

  @Test
  func `soft remote cluster fallback with includeInRegion true excludes antarctica troll from remote SF cluster`() throws {
    let sfNodes = (0..<20).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 0.5)
    }

    let result = try #require(MapCameraFit.fit(
      sfNodes + [Self.antarctica],
      anchor: .soft(Self.london, includeInRegion: true)
    ))

    #expect(result.excludedCount == 1)
    #expect(result.region.span.longitudeDelta < 5.0)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(!Self.covers(result.region, Self.london))
    #expect(!Self.covers(result.region, Self.antarctica))
    #expect(Self.covers(result.fullRegion, Self.london))
    #expect(Self.covers(result.fullRegion, Self.antarctica))
  }

  @Test
  func `soft lone outlier respects includeInRegion when no remote cluster exists`() throws {
    let included = try #require(MapCameraFit.fit(
      [Self.antarctica],
      anchor: .soft(Self.london, includeInRegion: true)
    ))
    #expect(included.excludedCount == 1)
    #expect(Self.covers(included.region, Self.london))
    #expect(!Self.covers(included.region, Self.antarctica))
    #expect(Self.covers(included.fullRegion, Self.antarctica))

    let unanchored = try #require(MapCameraFit.fit(
      [Self.antarctica],
      anchor: .soft(Self.london, includeInRegion: false)
    ))
    #expect(unanchored.excludedCount == 0)
    #expect(Self.covers(unanchored.region, Self.antarctica))
  }

  @Test
  func `pinned anchor stays on anchor even when bogus neighbors cluster elsewhere`() throws {
    let bogusCluster = [
      CLLocationCoordinate2D(latitude: 1.0, longitude: 1.0),
      CLLocationCoordinate2D(latitude: 1.05, longitude: 1.05)
    ]

    let result = try #require(MapCameraFit.fit(
      bogusCluster,
      anchor: .pinned(Self.seattle)
    ))

    #expect(result.excludedCount == 2)
    #expect(Self.covers(result.region, Self.seattle))
    #expect(!Self.covers(result.region, bogusCluster[0]))
    #expect(Self.covers(result.fullRegion, bogusCluster[0]))
  }

  // MARK: - Anchorless Dense Ball & Scale

  @Test
  func `anchorless keeps two distant pins without dropping either`() throws {
    let result = try #require(MapCameraFit.fit([Self.sanFrancisco, Self.london], anchor: .none))

    #expect(result.excludedCount == 0)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(Self.covers(result.region, Self.london))
  }

  @Test
  func `anchorless rejects third outlier pin when two pins form a local cluster`() throws {
    let oakland = CLLocationCoordinate2D(latitude: 37.8044, longitude: -122.2712)
    let result = try #require(MapCameraFit.fit([Self.sanFrancisco, oakland, Self.tokyo], anchor: .none))

    #expect(result.excludedCount == 1)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(Self.covers(result.region, oakland))
    #expect(!Self.covers(result.region, Self.tokyo))
  }

  @Test
  func `anchorless resists 45 percent scattered trolls`() throws {
    let local = (0..<11).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index) * 1.5)
    }
    let scatteredTrolls = (0..<9).map { index in
      CLLocationCoordinate2D(latitude: -60.0 + Double(index) * 14.0, longitude: -40.0 + Double(index) * 20.0)
    }

    let result = try #require(MapCameraFit.fit(local + scatteredTrolls, anchor: .none))

    #expect(result.excludedCount == 9)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(result.region.span.longitudeDelta < 5.0)
  }

  @Test
  func `anchorless keeps sparse pins when no dense cluster exists`() throws {
    let result = try #require(MapCameraFit.fit(
      [Self.sanFrancisco, Self.newYork, Self.london],
      anchor: .none
    ))

    #expect(result.excludedCount == 0)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(Self.covers(result.region, Self.newYork))
    #expect(Self.covers(result.region, Self.london))
  }

  @Test
  func `anchorless antimeridian cluster rejects european outlier`() throws {
    let west = CLLocationCoordinate2D(latitude: -16.5, longitude: 179.5)
    let east = CLLocationCoordinate2D(latitude: -16.8, longitude: -179.5)

    let result = try #require(MapCameraFit.fit([west, east, Self.paris], anchor: .none))

    #expect(result.excludedCount == 1)
    #expect(result.region.span.longitudeDelta < 5.0)
    #expect(Self.covers(result.region, west))
    #expect(Self.covers(result.region, east))
    #expect(!Self.covers(result.region, Self.paris))
  }

  @Test
  func `anchorless stride sampling handles 600 coordinates accurately`() throws {
    let local = (0..<580).map { index in
      Self.offsetNorth(from: Self.sanFrancisco, kilometers: Double(index % 20) * 0.5)
    }
    let far = (0..<20).map { index in
      Self.offsetNorth(from: Self.london, kilometers: Double(index) * 0.5)
    }

    let result = try #require(MapCameraFit.fit(local + far, anchor: .none))

    #expect(result.excludedCount == 20)
    #expect(Self.covers(result.region, Self.sanFrancisco))
    #expect(!Self.covers(result.region, Self.london))
  }

  // MARK: - Deduplication

  @Test
  func `deduplicated collapses exact repeats before counting`() throws {
    let oakland = CLLocationCoordinate2D(latitude: 37.8044, longitude: -122.2712)
    let repeats = Array(repeating: Self.sanFrancisco, count: 200) + [oakland, Self.antarctica, Self.antarctica]

    let unique = MapCameraFit.deduplicated(repeats, excluding: nil)
    #expect(unique.count == 3)

    let result = try #require(MapCameraFit.fit(unique, anchor: .soft(Self.sanFrancisco, includeInRegion: true)))
    #expect(result.excludedCount == 1)
    #expect(Self.covers(result.region, oakland))
    #expect(!Self.covers(result.region, Self.antarctica))
  }
}
