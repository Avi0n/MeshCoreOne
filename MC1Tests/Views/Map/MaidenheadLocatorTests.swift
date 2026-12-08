import Foundation
import MC1Services
import Testing

@Suite("Maidenhead locator")
struct MaidenheadLocatorTests {
  @Test(arguments: [
    (47.6062, -122.3321, MaidenheadLocator.Precision.field, "CN"),
    (47.6062, -122.3321, MaidenheadLocator.Precision.square, "CN87"),
    (47.6062, -122.3321, MaidenheadLocator.Precision.subsquare, "CN87uo"),
    (48.0, -122.3321, MaidenheadLocator.Precision.square, "CN88"),
    (48.0 - 1e-6, -122.3321, MaidenheadLocator.Precision.square, "CN87"),
    (47.6062, -122.0, MaidenheadLocator.Precision.square, "CN97"),
    (47.6062, -122.0 - 1e-6, MaidenheadLocator.Precision.square, "CN87"),
    (47.0, -124.0, MaidenheadLocator.Precision.square, "CN87"),
    (90.0, -122.3321, MaidenheadLocator.Precision.field, "CR"),
    (90.0.nextDown, -122.3321, MaidenheadLocator.Precision.subsquare, "CR89ux"),
    (-90.0, -122.3321, MaidenheadLocator.Precision.field, "CA"),
    (47.6062, 180.0, MaidenheadLocator.Precision.field, "AN"),
    (47.6062, -180.0, MaidenheadLocator.Precision.field, "AN"),
    (47.6062, 180.0.nextDown, MaidenheadLocator.Precision.subsquare, "RN97xo"),
    (0.0, 0.0, MaidenheadLocator.Precision.square, "JJ00"),
    (0.0, 0.0, MaidenheadLocator.Precision.subsquare, "JJ00aa"),
  ])
  func encode(
    _ latitude: Double,
    _ longitude: Double,
    _ precision: MaidenheadLocator.Precision,
    _ expected: String
  ) {
    #expect(MaidenheadLocator.encode(latitude: latitude, longitude: longitude, precision: precision) == expected)
  }

  @Test
  func `out of range and non-finite values return nil`() {
    #expect(MaidenheadLocator.encode(latitude: .nan, longitude: 0, precision: .field) == nil)
    #expect(MaidenheadLocator.encode(latitude: .infinity, longitude: 0, precision: .field) == nil)
    #expect(MaidenheadLocator.encode(latitude: 90.1, longitude: 0, precision: .field) == nil)
    #expect(MaidenheadLocator.encode(latitude: -90.1, longitude: 0, precision: .field) == nil)
    #expect(MaidenheadLocator.encode(latitude: 0, longitude: 180.1, precision: .field) == nil)
    #expect(MaidenheadLocator.encode(latitude: 0, longitude: -180.1, precision: .field) == nil)
  }

  @Test
  func `every subsquare southwest edge round-trips back to its code`() {
    let fields = Array("ABCDEFGHIJKLMNOPQR")
    let subsquares = Array("abcdefghijklmnopqrstuvwx")
    let fieldLongitudeSpan = 20.0
    let fieldLatitudeSpan = 10.0
    let squareLongitudeSpan = 2.0
    let squareLatitudeSpan = 1.0
    let subsquareLongitudeSpan = 5.0 / 60.0
    let subsquareLatitudeSpan = 2.5 / 60.0
    for fieldIndex in fields.indices {
      for square in 0..<10 {
        for subIndex in subsquares.indices {
          let longitude = -180.0
            + Double(fieldIndex) * fieldLongitudeSpan
            + Double(square) * squareLongitudeSpan
            + Double(subIndex) * subsquareLongitudeSpan
          let lonCode = "\(fields[fieldIndex])A\(square)0\(subsquares[subIndex])a"
          #expect(
            MaidenheadLocator.encode(latitude: -90, longitude: longitude, precision: .subsquare) == lonCode
          )

          let latitude = -90.0
            + Double(fieldIndex) * fieldLatitudeSpan
            + Double(square) * squareLatitudeSpan
            + Double(subIndex) * subsquareLatitudeSpan
          let latCode = "A\(fields[fieldIndex])0\(square)a\(subsquares[subIndex])"
          #expect(
            MaidenheadLocator.encode(latitude: latitude, longitude: -180, precision: .subsquare) == latCode
          )
        }
      }
    }
  }
}
