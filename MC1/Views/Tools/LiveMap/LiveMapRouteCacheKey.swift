import CoreLocation
import Foundation

/// What a cached route depends on: the node index and this radio's position. The position
/// is rounded so a moving phone fallback does not clear the cache on every update.
struct LiveMapRouteCacheKey: Equatable {
  /// Movement that re-resolves cached routes. Provisional; tuned on a real mesh.
  static let anchorMovementThreshold: CLLocationDistance = 250

  let indexVersion: Int
  let anchor: CLLocationCoordinate2D?

  /// Keeps the current anchor unless presence changed or the position moved past the threshold.
  func updated(indexVersion newVersion: Int, location: CLLocationCoordinate2D?) -> LiveMapRouteCacheKey {
    let newAnchor: CLLocationCoordinate2D? = switch (anchor, location) {
    case let (current?, next?):
      Self.distance(current, next) > Self.anchorMovementThreshold ? next : current
    default:
      location
    }
    return LiveMapRouteCacheKey(indexVersion: newVersion, anchor: newAnchor)
  }

  static func == (lhs: LiveMapRouteCacheKey, rhs: LiveMapRouteCacheKey) -> Bool {
    lhs.indexVersion == rhs.indexVersion
      && lhs.anchor?.latitude == rhs.anchor?.latitude
      && lhs.anchor?.longitude == rhs.anchor?.longitude
  }

  private static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> CLLocationDistance {
    CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
      .distance(from: CLLocation(latitude: rhs.latitude, longitude: rhs.longitude))
  }
}
