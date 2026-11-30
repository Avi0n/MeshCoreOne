import CoreLocation
import Foundation
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing

@MainActor
@Suite("LiveMapTrailPathCache")
struct LiveMapTrailPathCacheTests {
  private let index = LiveMapNodeIndex(contacts: [
    LiveMapFixtures.contact(0x10, 0x01, "A", latitude: 40.0),
    LiveMapFixtures.contact(0x20, 0x01, "B", latitude: 40.1),
  ], discoveredNodes: [])

  private func trail(radioLatitude: Double) -> LiveMapAnimationScheduler.Trail {
    let route = LiveMapRouteResolver.route(
      for: LiveMapFixtures.floodEntry(path: [0x10, 0x20]),
      index: index,
      radioLocation: LiveMapFixtures.coordinate(radioLatitude)
    )
    return LiveMapAnimationScheduler.Trail(route: route, packetHash: "p", payloadType: .groupText, lastSeen: .now)
  }

  private func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint? {
    CGPoint(x: coordinate.longitude * 100, y: coordinate.latitude * 100)
  }

  @Test
  func `a route that moves under the same signature is re-projected`() {
    let cache = LiveMapTrailPathCache()
    let before = trail(radioLatitude: 40.6)
    let after = trail(radioLatitude: 41.0)
    #expect(LiveMapAnimationScheduler.RouteSignature(before.route) == LiveMapAnimationScheduler.RouteSignature(after.route))

    let first = cache.paths(for: before, version: 0, project: project)
    let second = cache.paths(for: after, version: 0, project: project)

    #expect(first.solid != second.solid)
    #expect(second.solid == cache.paths(for: after, version: 0, project: project).solid)
  }
}
