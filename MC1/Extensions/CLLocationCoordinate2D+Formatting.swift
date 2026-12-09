import CoreLocation
import MC1Services

extension CLLocationCoordinate2D {
  var formattedString: String {
    "\(latitude.formatted(.number.precision(.fractionLength(6)))), \(longitude.formatted(.number.precision(.fractionLength(6))))"
  }

  var maidenheadSubsquare: String? {
    MaidenheadLocator.encode(latitude: latitude, longitude: longitude, precision: .subsquare)
  }
}
