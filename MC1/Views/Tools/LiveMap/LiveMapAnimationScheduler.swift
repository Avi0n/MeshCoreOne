import CoreLocation
import Foundation
import MC1Services

/// Streaks, trails, and hop crossings as a pure function of time. Crossing times are fixed
/// when a route is scheduled, so a pulse lands on time at any frame rate.
struct LiveMapAnimationScheduler {
  /// One distinct route of one packet.
  struct AnimationKey: Hashable {
    let packetHash: String
    let route: RouteSignature
    /// Zero for a live arrival; a replay pass or a selection highlight uses a fresh value,
    /// so a packet that already animated live animates again.
    var replay: Int = 0
  }

  /// A route's identity: the hops it names, in order, and where it started.
  struct RouteSignature: Hashable {
    let hopHashes: [Data]
    let originName: String?

    init(_ route: LiveMapRoute) {
      hopHashes = route.hops.map(\.hash)
      originName = route.origin?.name
    }
  }

  struct Crossing: Equatable, Identifiable {
    enum Kind: Equatable {
      case hop(index: Int, confidence: LiveMapRoute.Confidence)
      case arrival
    }

    struct ID: Hashable {
      let animation: AnimationKey
      let waypoint: Int
    }

    let id: ID
    let kind: Kind
    let time: Date
    let coordinate: CLLocationCoordinate2D
    let payloadType: PayloadType
    /// The first route of its packet to animate; later repeats play no arrival sound.
    let isFirstOfPacket: Bool

    static func == (lhs: Crossing, rhs: Crossing) -> Bool {
      lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.time == rhs.time
        && lhs.payloadType == rhs.payloadType && lhs.isFirstOfPacket == rhs.isFirstOfPacket
    }
  }

  struct Animation: Identifiable {
    let id: AnimationKey
    let route: LiveMapRoute
    let payloadType: PayloadType
    let start: Date
    /// Travel time for the route's length at the scheduled speed.
    let travelDuration: TimeInterval
    let waypoints: [LiveMapRoute.Waypoint]
    let crossings: [Crossing]

    var travelEnd: Date {
      start.addingTimeInterval(travelDuration)
    }

    /// When the last pulse or ripple has faded.
    var end: Date {
      (crossings.last?.time ?? travelEnd).addingTimeInterval(LiveMapAnimationScheduler.pulseDuration)
    }

    /// Eased route progress, 0 to 1.
    func progress(at now: Date) -> Double {
      guard travelDuration > 0 else { return 1 }
      return LiveMapAnimationScheduler.easing.progress(atTime: now.timeIntervalSince(start) / travelDuration)
    }
  }

  struct Trail: Equatable {
    let route: LiveMapRoute
    /// The latest packet that took this route, which a tap on the trail selects.
    let packetHash: String
    let payloadType: PayloadType
    let lastSeen: Date

    func opacity(at now: Date) -> Double {
      let age = now.timeIntervalSince(lastSeen)
      return max(0, 1 - age / LiveMapAnimationScheduler.trailLifetime)
    }
  }

  static let easing = LiveMapEasing.streak
  /// Streaks cover the map at one speed, so a long route takes longer than a short hop.
  /// Provisional; tuned on a real mesh.
  static let groundSpeedMetersPerSecond: CLLocationDistance = 15000
  /// Keeps a short hop visible and a cross-region route from crawling.
  static let travelDurationRange: ClosedRange<TimeInterval> = 1.2...4.0
  /// A pulse or ripple from its crossing until it has faded; not scaled by replay speed.
  static let pulseDuration: TimeInterval = 1.4
  static let maxConcurrentAnimations = 12
  /// Provisional; tuned on a real mesh.
  static let trailLifetime: TimeInterval = 120
  /// Provisional; tuned on a real mesh.
  static let maxDrawnTrails = 40

  private(set) var animations: [Animation] = []
  private var trailsBySignature: [RouteSignature: Trail] = [:]
  /// Keys already animated, kept for `trailLifetime` so a repeat of the same route does not re-animate.
  private var animatedAt: [AnimationKey: Date] = [:]
  private var animatedPackets: [PacketPass: Date] = [:]

  private struct PacketPass: Hashable {
    let packetHash: String
    let replay: Int
  }

  var isEmpty: Bool {
    animations.isEmpty && trailsBySignature.isEmpty
  }

  /// Schedules a route unless the same `(packetHash, route)` already animated.
  /// Returns whether it was scheduled.
  @discardableResult
  mutating func schedule(
    route: LiveMapRoute,
    packetHash: String,
    payloadType: PayloadType,
    at start: Date,
    speed: Double,
    replay: Int = 0
  ) -> Bool {
    let signature = RouteSignature(route)
    let key = AnimationKey(packetHash: packetHash, route: signature, replay: replay)
    prune(at: start)
    guard animatedAt[key] == nil else { return false }
    animatedAt[key] = start
    let pass = PacketPass(packetHash: packetHash, replay: replay)
    let isFirstOfPacket = animatedPackets[pass] == nil
    animatedPackets[pass] = start

    if route.hasDrawableGeometry {
      trailsBySignature[signature] = Trail(route: route, packetHash: packetHash, payloadType: payloadType, lastSeen: start)
    }

    let travel = route.travelSegments.isEmpty ? 0 : Self.travelDuration(forMeters: route.travelLengthMeters)
      / max(speed, .leastNonzeroMagnitude)
    let waypoints = route.travelWaypoints
    let animation = Animation(
      id: key,
      route: route,
      payloadType: payloadType,
      start: start,
      travelDuration: travel,
      waypoints: waypoints,
      crossings: Self.crossings(
        for: route,
        waypoints: waypoints,
        key: key,
        payloadType: payloadType,
        start: start,
        travel: travel,
        isFirstOfPacket: isFirstOfPacket
      )
    )
    animations.append(animation)
    while animations.count > Self.maxConcurrentAnimations {
      animations.removeFirst()
    }
    return true
  }

  /// Travel time at 1× and `groundSpeedMetersPerSecond`, clamped to `travelDurationRange`.
  static func travelDuration(forMeters meters: CLLocationDistance) -> TimeInterval {
    let duration = meters / groundSpeedMetersPerSecond
    return min(max(duration, travelDurationRange.lowerBound), travelDurationRange.upperBound)
  }

  func activeAnimations(at now: Date) -> [Animation] {
    animations.filter { $0.start <= now && now < $0.end }
  }

  /// Crossings with `after < time <= through`, in time order. Querying consecutive
  /// intervals returns each crossing exactly once.
  func crossings(after: Date, through: Date) -> [Crossing] {
    animations
      .flatMap(\.crossings)
      .filter { $0.time > after && $0.time <= through }
      .sorted { $0.time < $1.time }
  }

  /// Trails still visible, newest first, at most `maxDrawnTrails`.
  func trails(at now: Date) -> [Trail] {
    let live = trailsBySignature.values
      .filter { $0.lastSeen <= now && $0.opacity(at: now) > 0 }
      .sorted { $0.lastSeen > $1.lastSeen }
    return Array(live.prefix(Self.maxDrawnTrails))
  }

  var hasPendingWork: Bool {
    !animations.isEmpty || !trailsBySignature.isEmpty
  }

  /// Drops finished animations and expired trails and dedupe keys.
  mutating func prune(at now: Date) {
    animations.removeAll { $0.end <= now }
    trailsBySignature = trailsBySignature.filter { $0.value.opacity(at: now) > 0 }
    let cutoff = now.addingTimeInterval(-Self.trailLifetime)
    animatedAt = animatedAt.filter { $0.value > cutoff }
    animatedPackets = animatedPackets.filter { $0.value > cutoff }
  }

  mutating func removeAll() {
    self = LiveMapAnimationScheduler()
  }

  private static func crossings(
    for route: LiveMapRoute,
    waypoints: [LiveMapRoute.Waypoint],
    key: AnimationKey,
    payloadType: PayloadType,
    start: Date,
    travel: TimeInterval,
    isFirstOfPacket: Bool
  ) -> [Crossing] {
    var result: [Crossing] = []
    let total = waypoints.last?.distanceMeters ?? 0
    for (position, waypoint) in waypoints.enumerated() {
      let fraction: Double = if total > 0 {
        waypoint.distanceMeters / total
      } else {
        waypoints.count > 1 ? Double(position) / Double(waypoints.count - 1) : 1
      }
      let time = start.addingTimeInterval(travel * easing.time(atProgress: fraction))
      let kind: Crossing.Kind
      if let hopIndex = waypoint.hopIndex {
        kind = .hop(index: hopIndex, confidence: route.hops[hopIndex].confidence)
      } else if position == waypoints.count - 1, route.arrival != nil {
        kind = .arrival
      } else {
        continue
      }
      result.append(Crossing(
        id: Crossing.ID(animation: key, waypoint: position),
        kind: kind,
        time: time,
        coordinate: waypoint.coordinate,
        payloadType: payloadType,
        isFirstOfPacket: isFirstOfPacket
      ))
    }
    if waypoints.isEmpty, let arrival = route.arrival {
      result.append(Crossing(
        id: Crossing.ID(animation: key, waypoint: 0),
        kind: .arrival,
        time: start,
        coordinate: arrival,
        payloadType: payloadType,
        isFirstOfPacket: isFirstOfPacket
      ))
    }
    return result
  }
}
