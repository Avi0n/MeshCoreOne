import CoreLocation
import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("LiveMapAnimationScheduler")
struct LiveMapAnimationSchedulerTests {
  private let start = Date(timeIntervalSince1970: 1_000_000)

  /// Three repeaters in a line, then this radio.
  private let index = LiveMapNodeIndex(contacts: [
    LiveMapFixtures.contact(0x10, 0x01, "A", latitude: 40.0),
    LiveMapFixtures.contact(0x20, 0x01, "B", latitude: 40.1),
    LiveMapFixtures.contact(0x30, 0x01, "C", latitude: 40.3),
  ], discoveredNodes: [])

  private func route(_ path: [UInt8]) -> LiveMapRoute {
    LiveMapRouteResolver.route(
      for: LiveMapFixtures.floodEntry(path: path),
      index: index,
      radioLocation: LiveMapFixtures.coordinate(40.6)
    )
  }

  @Test
  func `the same packet and route animates once and distinct routes each animate`() {
    var scheduler = LiveMapAnimationScheduler()

    let first = scheduler.schedule(route: route([0x10, 0x20]), packetHash: "p", payloadType: .groupText, at: start, speed: 1)
    let repeated = scheduler.schedule(route: route([0x10, 0x20]), packetHash: "p", payloadType: .groupText, at: start, speed: 1)
    let distinct = scheduler.schedule(route: route([0x30]), packetHash: "p", payloadType: .groupText, at: start, speed: 1)

    #expect(first)
    #expect(!repeated)
    #expect(distinct)

    #expect(scheduler.animations.count == 2)
  }

  @Test
  func `concurrent streaks never exceed the cap`() {
    var scheduler = LiveMapAnimationScheduler()
    for value in 0..<(LiveMapAnimationScheduler.maxConcurrentAnimations + 8) {
      scheduler.schedule(route: route([0x10]), packetHash: "p\(value)", payloadType: .advert, at: start, speed: 1)
    }

    #expect(scheduler.animations.count == LiveMapAnimationScheduler.maxConcurrentAnimations)
    #expect(scheduler.animations.first?.id.packetHash == "p8")
  }

  @Test
  func `needsPrune stays false until an animation or trail expires`() {
    var scheduler = LiveMapAnimationScheduler()
    #expect(!scheduler.needsPrune(at: start))

    let route = route([0x10, 0x20])
    scheduler.schedule(route: route, packetHash: "p", payloadType: .groupText, at: start, speed: 1)
    let animationEnd = scheduler.animations[0].end
    #expect(!scheduler.needsPrune(at: start))
    #expect(!scheduler.needsPrune(at: animationEnd.addingTimeInterval(-0.01)))
    #expect(scheduler.needsPrune(at: animationEnd))

    scheduler.prune(at: animationEnd)
    #expect(!scheduler.needsPrune(at: animationEnd))

    let trailEnd = start.addingTimeInterval(LiveMapAnimationScheduler.trailLifetime)
    #expect(!scheduler.needsPrune(at: trailEnd.addingTimeInterval(-0.01)))
    #expect(scheduler.needsPrune(at: trailEnd))
  }

  @Test
  func `a burst of distinct routes stays under the trail cap and fades out`() {
    var scheduler = LiveMapAnimationScheduler()
    let burst = LiveMapAnimationScheduler.maxDrawnTrails + 10
    for value in 0..<burst {
      let distinct = LiveMapRoute(
        origin: nil,
        hops: [],
        arrival: LiveMapFixtures.coordinate(40.6),
        segments: [LiveMapRoute.Segment(
          kind: .heard,
          from: LiveMapFixtures.coordinate(40.0 + Double(value) * 0.001),
          to: LiveMapFixtures.coordinate(40.6),
          isUncertain: false,
          fromHopIndex: nil,
          toHopIndex: nil
        )]
      )
      let withOrigin = LiveMapRoute(
        origin: LiveMapRoute.Origin(name: "Origin \(value)", coordinate: distinct.segments[0].from, confidence: .exact),
        hops: distinct.hops,
        arrival: distinct.arrival,
        segments: distinct.segments
      )
      scheduler.schedule(route: withOrigin, packetHash: "p\(value)", payloadType: .advert, at: start, speed: 1)
    }

    #expect(scheduler.trails(at: start).count == LiveMapAnimationScheduler.maxDrawnTrails)
    let afterLifetime = start.addingTimeInterval(LiveMapAnimationScheduler.trailLifetime)
    #expect(scheduler.trails(at: afterLifetime).isEmpty)
    scheduler.prune(at: afterLifetime)
    #expect(scheduler.animations.isEmpty)
    #expect(!scheduler.hasTrails)
  }

  @Test(arguments: [1.0, 4.0])
  func `crossings are reported once at analytic times however the interval is stepped`(speed: Double) {
    var scheduler = LiveMapAnimationScheduler()
    let route = route([0x10, 0x20, 0x30])
    scheduler.schedule(route: route, packetHash: "p", payloadType: .groupText, at: start, speed: speed)
    let travel = LiveMapAnimationScheduler.travelDuration(forMeters: route.travelLengthMeters) / speed
    let end = start.addingTimeInterval(travel + 0.01)

    let coarse = steppedCrossings(scheduler, steps: 2, through: end)
    let fine = steppedCrossings(scheduler, steps: 120, through: end)

    #expect(coarse.map(\.id) == fine.map(\.id))
    #expect(coarse.map(\.time) == fine.map(\.time))
    #expect(Set(fine.map(\.id)).count == fine.count)
    #expect(fine.count == 4)

    let waypoints = route.travelWaypoints
    let total = waypoints.last?.distanceMeters ?? 0
    for crossing in fine {
      let fraction = waypoints[crossing.id.waypoint].distanceMeters / total
      let expected = start.addingTimeInterval(travel * LiveMapEasing.streak.time(atProgress: fraction))
      #expect(abs(crossing.time.timeIntervalSince(expected)) < 1e-9)
    }
    #expect(fine.last?.kind == .arrival)
  }

  @Test
  func `streaks move at one ground speed, bounded for very short and very long routes`() {
    let speed = LiveMapAnimationScheduler.groundSpeedMetersPerSecond
    let bounds = LiveMapAnimationScheduler.travelDurationRange
    let shorter = bounds.lowerBound + 0.5
    let longer = bounds.upperBound - 0.5

    #expect(abs(LiveMapAnimationScheduler.travelDuration(forMeters: speed * shorter) - shorter) < 1e-9)
    #expect(abs(LiveMapAnimationScheduler.travelDuration(forMeters: speed * longer) - longer) < 1e-9)
    #expect(LiveMapAnimationScheduler.travelDuration(forMeters: 1) == bounds.lowerBound)
    #expect(LiveMapAnimationScheduler.travelDuration(forMeters: speed * bounds.upperBound * 10) == bounds.upperBound)
  }

  @Test
  func `replay speed scales travel time and not pulse time`() {
    var scheduler = LiveMapAnimationScheduler()
    let route = route([0x10, 0x20])
    scheduler.schedule(route: route, packetHash: "p", payloadType: .groupText, at: start, speed: 4)
    let animation = scheduler.animations[0]

    #expect(animation.travelDuration == LiveMapAnimationScheduler.travelDuration(forMeters: route.travelLengthMeters) / 4)
    let lastCrossing = animation.crossings.last?.time ?? start
    #expect(abs(animation.end.timeIntervalSince(lastCrossing) - LiveMapAnimationScheduler.pulseDuration) < 1e-6)
  }

  @Test
  func `the easing inverse round-trips`() {
    for progress in stride(from: 0.0, through: 1.0, by: 0.1) {
      let time = LiveMapEasing.streak.time(atProgress: progress)
      #expect(abs(LiveMapEasing.streak.progress(atTime: time) - progress) < 1e-6)
    }
  }

  private func steppedCrossings(
    _ scheduler: LiveMapAnimationScheduler,
    steps: Int,
    through end: Date
  ) -> [LiveMapAnimationScheduler.Crossing] {
    let span = end.timeIntervalSince(start)
    var previous = start.addingTimeInterval(-1)
    var result: [LiveMapAnimationScheduler.Crossing] = []
    for step in 1...steps {
      let next = start.addingTimeInterval(span * Double(step) / Double(steps))
      result += scheduler.crossings(after: previous, through: next)
      previous = next
    }
    return result
  }
}
