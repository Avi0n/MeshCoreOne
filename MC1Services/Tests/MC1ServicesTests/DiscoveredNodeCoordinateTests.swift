import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("Discovered node coordinates")
struct DiscoveredNodeCoordinateTests {
  private static func makeNode(latitude: Double, longitude: Double) -> DiscoveredNodeDTO {
    DiscoveredNodeDTO(
      id: UUID(),
      radioID: UUID(),
      publicKey: Data(repeating: 0x11, count: ProtocolLimits.publicKeySize),
      name: "Node",
      typeRawValue: ContactType.repeater.rawValue,
      lastHeard: Date(timeIntervalSince1970: 1000),
      lastAdvertTimestamp: 1000,
      latitude: latitude,
      longitude: longitude,
      outPathLength: PacketBuilder.floodPathSentinel,
      outPath: Data(),
      inboundHopCount: nil,
      inboundHopAdvertTimestamp: nil
    )
  }

  @Test(arguments: [
    (0.0, 0.0),
    (91.0, 0.0),
    (-91.0, 0.0),
    (0.0, 181.0),
    (0.0, -181.0),
    (Double.nan, -122.0),
    (37.7, Double.nan),
    (Double.infinity, -122.0),
    (37.7, -Double.infinity),
  ])
  func `invalid or unset coordinates report hasLocation false`(latitude: Double, longitude: Double) {
    #expect(!Self.makeNode(latitude: latitude, longitude: longitude).hasLocation)
  }

  @Test(arguments: [
    (37.7749, -122.4194),
    (90.0, 180.0),
    (-90.0, -180.0),
    (0.0, 10.0),
    (10.0, 0.0),
  ])
  func `valid non-zero fixes report hasLocation true`(latitude: Double, longitude: Double) {
    #expect(Self.makeNode(latitude: latitude, longitude: longitude).hasLocation)
  }
}
