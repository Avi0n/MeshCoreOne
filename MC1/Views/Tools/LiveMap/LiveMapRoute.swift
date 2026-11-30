import CoreLocation
import Foundation

/// One received packet's route as this radio can know it: where it started (when
/// known), the hops it took, and the typed segments the map draws.
struct LiveMapRoute: Equatable {
  enum Confidence: Equatable {
    /// The prefix matches exactly one repeater.
    case exact
    /// Several repeaters share the prefix; the one nearest a resolved neighbor is shown.
    case fallback
    /// Placed, but farther than `LiveMapRouteResolver.implausibleHopDistanceMeters` from its neighbors.
    case implausible
    /// No located repeater matches, so the hop is not placed.
    case unresolved

    var isUncertain: Bool {
      self != .exact
    }
  }

  struct Hop: Equatable {
    let hash: Data
    /// The resolved repeater's public key, when placed.
    let publicKey: Data?
    let name: String?
    let coordinate: CLLocationCoordinate2D?
    let confidence: Confidence
    /// Located repeaters that share this prefix.
    let candidateCount: Int
    /// A trace target the packet has not reached yet.
    let isAhead: Bool

    static func == (lhs: Hop, rhs: Hop) -> Bool {
      lhs.hash == rhs.hash
        && lhs.publicKey == rhs.publicKey
        && lhs.name == rhs.name
        && lhs.coordinate?.latitude == rhs.coordinate?.latitude
        && lhs.coordinate?.longitude == rhs.coordinate?.longitude
        && lhs.confidence == rhs.confidence
        && lhs.candidateCount == rhs.candidateCount
        && lhs.isAhead == rhs.isAhead
    }
  }

  /// The node that sent the packet, when the packet names it.
  struct Origin: Equatable {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let confidence: Confidence

    static func == (lhs: Origin, rhs: Origin) -> Bool {
      lhs.name == rhs.name
        && lhs.coordinate.latitude == rhs.coordinate.latitude
        && lhs.coordinate.longitude == rhs.coordinate.longitude
        && lhs.confidence == rhs.confidence
    }
  }

  struct Segment: Equatable {
    enum Kind: Equatable {
      /// The origin and hops in travel order.
      case travelled
      /// The last transmitting hop to this radio.
      case heard
      /// A trace's targets not reached yet.
      case ahead
    }

    let kind: Kind
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    /// Either end is a fallback or implausible match, or an unplaced hop was skipped.
    let isUncertain: Bool
    /// Index into `hops` of each end, or nil for the origin and this radio.
    let fromHopIndex: Int?
    let toHopIndex: Int?

    var isDashed: Bool {
      isUncertain || kind == .ahead
    }

    var lengthMeters: CLLocationDistance {
      CLLocation(latitude: from.latitude, longitude: from.longitude)
        .distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude))
    }

    static func == (lhs: Segment, rhs: Segment) -> Bool {
      lhs.kind == rhs.kind
        && lhs.from.latitude == rhs.from.latitude
        && lhs.from.longitude == rhs.from.longitude
        && lhs.to.latitude == rhs.to.latitude
        && lhs.to.longitude == rhs.to.longitude
        && lhs.isUncertain == rhs.isUncertain
        && lhs.fromHopIndex == rhs.fromHopIndex
        && lhs.toHopIndex == rhs.toHopIndex
    }
  }

  let origin: Origin?
  let hops: [Hop]
  /// This radio's position, or nil when it is unknown.
  let arrival: CLLocationCoordinate2D?
  let segments: [Segment]

  static let empty = LiveMapRoute(origin: nil, hops: [], arrival: nil, segments: [])

  static func == (lhs: LiveMapRoute, rhs: LiveMapRoute) -> Bool {
    lhs.origin == rhs.origin
      && lhs.hops == rhs.hops
      && lhs.arrival?.latitude == rhs.arrival?.latitude
      && lhs.arrival?.longitude == rhs.arrival?.longitude
      && lhs.segments == rhs.segments
  }

  /// Segments the streak travels, in order. A trace's `ahead` segments are drawn but not travelled.
  var travelSegments: [Segment] {
    segments.filter { $0.kind != .ahead }
  }

  var travelLengthMeters: CLLocationDistance {
    travelSegments.reduce(0) { $0 + $1.lengthMeters }
  }

  var hasDrawableGeometry: Bool {
    !segments.isEmpty
  }

  /// A point the streak passes, with its distance along the travelled path.
  struct Waypoint: Equatable {
    let coordinate: CLLocationCoordinate2D
    let hopIndex: Int?
    let distanceMeters: CLLocationDistance

    static func == (lhs: Waypoint, rhs: Waypoint) -> Bool {
      lhs.coordinate.latitude == rhs.coordinate.latitude
        && lhs.coordinate.longitude == rhs.coordinate.longitude
        && lhs.hopIndex == rhs.hopIndex
        && lhs.distanceMeters == rhs.distanceMeters
    }
  }

  /// The travelled polyline's points in order, starting at the first segment's start.
  var travelWaypoints: [Waypoint] {
    let travel = travelSegments
    guard let first = travel.first else { return [] }
    var points = [Waypoint(coordinate: first.from, hopIndex: first.fromHopIndex, distanceMeters: 0)]
    var distance: CLLocationDistance = 0
    for segment in travel {
      distance += segment.lengthMeters
      points.append(Waypoint(coordinate: segment.to, hopIndex: segment.toHopIndex, distanceMeters: distance))
    }
    return points
  }
}
