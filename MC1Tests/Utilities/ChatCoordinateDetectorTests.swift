import CoreLocation
@testable import MC1
import Testing

@Suite("ChatCoordinateDetector Tests")
struct ChatCoordinateDetectorTests {
  @Test
  func `A valid decimal pair is detected`() {
    let coord = ChatCoordinateDetector.firstCoordinate(in: "Meet at 37.334900, -122.009020 tonight")
    #expect(coord != nil)
    #expect(abs((coord?.latitude ?? 0) - 37.3349) < 0.000001)
    #expect(abs((coord?.longitude ?? 0) - -122.00902) < 0.000001)
  }

  @Test
  func `An integer pair is not detected`() {
    #expect(ChatCoordinateDetector.firstCoordinate(in: "ratio is 3, 4 today") == nil)
  }

  @Test
  func `An out-of-range pair is rejected by the clamp, not the regex`() {
    // `200.0, 400.0` passes the \d{1,3} regex; only the -90...90 / -180...180
    // clamp rejects it. This is the sole validity gate for the thumbnail path.
    #expect(ChatCoordinateDetector.firstCoordinate(in: "bad 200.0, 400.0 coord") == nil)
  }

  @Test
  func `A three-number decimal list is treated as a list, not a coordinate`() {
    #expect(ChatCoordinateDetector.firstCoordinate(in: "values 1.0, 2.0, 3.0 here") == nil)
  }

  @Test
  func `A version-like string is not detected`() {
    #expect(ChatCoordinateDetector.firstCoordinate(in: "v1.2, 3.4 release") == nil)
  }

  @Test
  func `firstCoordinate returns nil when there is no coordinate`() {
    #expect(ChatCoordinateDetector.firstCoordinate(in: "no coordinates here") == nil)
  }

  @Test
  func `firstCoordinate returns the first of several coordinates`() {
    let coord = ChatCoordinateDetector.firstCoordinate(in: "A 10.0, 20.0 and B 30.0, 40.0")
    #expect(coord?.latitude == 10.0)
    #expect(coord?.longitude == 20.0)
  }

  @Test
  func `matches returns every valid coordinate in document order`() {
    let matches = ChatCoordinateDetector.matches(in: "A 10.0, 20.0 and B 30.0, 40.0")
    #expect(matches.count == 2)
    #expect(matches.first?.coordinate.latitude == 10.0)
    #expect(matches.last?.coordinate.latitude == 30.0)
  }

  @Test
  func `A coordinate ending a sentence is detected, period excluded`() {
    let coord = ChatCoordinateDetector.firstCoordinate(in: "Meet at 37.7749, -122.4194.")
    #expect(coord?.latitude == 37.7749)
  }

  @Test(arguments: [
    ("49.02530° N, 122.36100° W", 49.02530, -122.36100),
    ("33.8688° S, 151.2093° E", -33.8688, 151.2093),
    ("49.02530°N, 122.36100°W", 49.02530, -122.36100),
    ("49.02530°\u{00A0}N, 122.36100°\u{202F}W", 49.02530, -122.36100),
    ("49.02530° n, 122.36100° w", 49.02530, -122.36100),
    ("49° N, 122° W", 49.0, -122.0),
    ("Meet at 49.02530° N, 122.36100° W.", 49.02530, -122.36100),
    ("49.02530° N, 122.36100° W, 58m", 49.02530, -122.36100),
  ])
  func `Cardinal decimal-degree formats are detected with hemisphere sign`(
    input: String,
    expectedLat: Double,
    expectedLon: Double
  ) {
    let coord = ChatCoordinateDetector.firstCoordinate(in: input)
    #expect(coord != nil)
    #expect(abs((coord?.latitude ?? 0) - expectedLat) < 0.000001)
    #expect(abs((coord?.longitude ?? 0) - expectedLon) < 0.000001)
  }

  @Test
  func `Zero with south or west hemisphere normalizes to positive zero`() {
    let coord = ChatCoordinateDetector.firstCoordinate(in: "0.0° S, 0.0° W")
    #expect(coord?.latitude == 0.0)
    #expect(coord?.longitude == 0.0)
    #expect(coord?.latitude.sign == .plus)
    #expect(coord?.longitude.sign == .plus)
  }

  @Test(arguments: [
    "91.0° N, 122.0° W",
    "49.0° N, 181.0° W",
    "-49.02530° N, 122.36100° W",
    "49.02530° N, -122.36100° W",
    "49.02530, 122.36100° W",
    "49.02530° N, 122.36100",
    "0.5 s, 1.0 W",
    "49.02530° N, 122.36100° West",
  ])
  func `Malformed or out-of-range cardinal inputs are rejected`(input: String) {
    #expect(ChatCoordinateDetector.firstCoordinate(in: input) == nil)
  }

  @Test
  func `Mixed cardinal and signed coordinates preserve document order`() {
    let text = "Apple 49.02530° N, 122.36100° W then signed 10.0, 20.0"
    let matches = ChatCoordinateDetector.matches(in: text)
    #expect(matches.count == 2)
    #expect(abs((matches.first?.coordinate.latitude ?? 0) - 49.02530) < 0.000001)
    #expect(abs((matches.first?.coordinate.longitude ?? 0) - -122.36100) < 0.000001)
    #expect(matches.last?.coordinate.latitude == 10.0)
    #expect(matches.last?.coordinate.longitude == 20.0)
  }
}
