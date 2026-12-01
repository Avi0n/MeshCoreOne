import CoreLocation

extension CLLocationCoordinate2D {
  /// Great-circle (WGS-84) distance in meters to another coordinate.
  func distance(to other: CLLocationCoordinate2D) -> CLLocationDistance {
    CLLocation(latitude: latitude, longitude: longitude)
      .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
  }
}

extension [CLLocationCoordinate2D] {
  /// Total length in meters along the ordered coordinate chain, summing
  /// great-circle (WGS-84) distance between consecutive points. Nil for
  /// fewer than 2 points.
  ///
  /// Separate from `TracePathViewModel.calculateDistance(for:)` on purpose:
  /// that helper is all-or-nothing (nil if any hop lacks a location), whereas
  /// callers here pass already-located coordinates, so this always succeeds.
  func totalDistance() -> CLLocationDistance? {
    guard count >= 2 else { return nil }
    var meters: CLLocationDistance = 0
    for index in 0..<(count - 1) {
      meters += self[index].distance(to: self[index + 1])
    }
    return meters
  }
}
