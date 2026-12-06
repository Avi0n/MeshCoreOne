import CoreLocation
import MapKit
import MapLibre

private enum BoundingRegionConstants {
  static let minimumSpan = 0.01
  static let minimumLatitude = -90.0
  static let maximumLatitude = 90.0
  static let fullCircleDegrees = 360.0
  static let halfCircleDegrees = 180.0
  static let defaultPaddingMultiplier = 1.5
}

extension [CLLocationCoordinate2D] {
  /// Computes an antimeridian-safe bounding `MKCoordinateRegion` that fits all valid coordinates with padding.
  func boundingRegion(paddingMultiplier: Double = BoundingRegionConstants.defaultPaddingMultiplier) -> MKCoordinateRegion? {
    let valid = filter(CLLocationCoordinate2DIsValid)
    guard let first = valid.first else { return nil }

    var minLat = first.latitude
    var maxLat = first.latitude
    var longitudes: [Double] = []
    longitudes.reserveCapacity(valid.count)

    for coord in valid {
      minLat = Swift.min(minLat, coord.latitude)
      maxLat = Swift.max(maxLat, coord.latitude)
      longitudes.append(Self.normalizedLongitude(coord.longitude))
    }

    longitudes.sort()
    let (arcStart, arcSpan) = Self.shortestLongitudinalArc(sortedLongitudes: longitudes)

    let maxCenteredLat = BoundingRegionConstants.maximumLatitude - BoundingRegionConstants.minimumSpan / 2
    let rawCenterLat = (minLat + maxLat) / 2
    let centerLat = Swift.min(maxCenteredLat, Swift.max(-maxCenteredLat, rawCenterLat))

    var centerLon = arcStart + arcSpan / 2
    if centerLon > BoundingRegionConstants.halfCircleDegrees {
      centerLon -= BoundingRegionConstants.fullCircleDegrees
    } else if centerLon < -BoundingRegionConstants.halfCircleDegrees {
      centerLon += BoundingRegionConstants.fullCircleDegrees
    }
    centerLon = Swift.min(
      BoundingRegionConstants.halfCircleDegrees,
      Swift.max(-BoundingRegionConstants.halfCircleDegrees, centerLon)
    )

    let rawLatDelta = Swift.max(BoundingRegionConstants.minimumSpan, (maxLat - minLat) * paddingMultiplier)
    let rawLonDelta = Swift.max(BoundingRegionConstants.minimumSpan, arcSpan * paddingMultiplier)

    // Clamp spans so center ± span/2 stays within valid latitude and 360° longitude bounds
    let maxLatDelta = (BoundingRegionConstants.maximumLatitude - abs(centerLat)) * 2
    let latDelta = Swift.max(BoundingRegionConstants.minimumSpan, Swift.min(rawLatDelta, maxLatDelta))
    let lonDelta = Swift.min(rawLonDelta, BoundingRegionConstants.fullCircleDegrees)

    return MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
      span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
    )
  }

  private static func normalizedLongitude(_ longitude: Double) -> Double {
    var wrapped = longitude.truncatingRemainder(dividingBy: BoundingRegionConstants.fullCircleDegrees)
    if wrapped >= BoundingRegionConstants.halfCircleDegrees {
      wrapped -= BoundingRegionConstants.fullCircleDegrees
    } else if wrapped < -BoundingRegionConstants.halfCircleDegrees {
      wrapped += BoundingRegionConstants.fullCircleDegrees
    }
    return wrapped == BoundingRegionConstants.halfCircleDegrees ? -BoundingRegionConstants.halfCircleDegrees : wrapped
  }

  private static func shortestLongitudinalArc(sortedLongitudes: [Double]) -> (start: Double, span: Double) {
    guard sortedLongitudes.count > 1, let first = sortedLongitudes.first, let last = sortedLongitudes.last else {
      return (sortedLongitudes.first ?? 0, 0)
    }

    var maxGap = (first + BoundingRegionConstants.fullCircleDegrees) - last
    var arcStart = first

    for index in 0..<(sortedLongitudes.count - 1) {
      let gap = sortedLongitudes[index + 1] - sortedLongitudes[index]
      if gap > maxGap {
        maxGap = gap
        arcStart = sortedLongitudes[index + 1]
      }
    }

    return (arcStart, Swift.max(0, BoundingRegionConstants.fullCircleDegrees - maxGap))
  }
}

extension MKCoordinateRegion {
  func toMLNCoordinateBounds() -> MLNCoordinateBounds {
    let southLatitude = min(
      BoundingRegionConstants.maximumLatitude,
      max(BoundingRegionConstants.minimumLatitude, center.latitude - span.latitudeDelta / 2)
    )
    let northLatitude = min(
      BoundingRegionConstants.maximumLatitude,
      max(BoundingRegionConstants.minimumLatitude, center.latitude + span.latitudeDelta / 2)
    )
    return MLNCoordinateBounds(
      sw: CLLocationCoordinate2D(
        latitude: southLatitude,
        longitude: center.longitude - span.longitudeDelta / 2
      ),
      ne: CLLocationCoordinate2D(
        latitude: northLatitude,
        longitude: center.longitude + span.longitudeDelta / 2
      )
    )
  }
}
