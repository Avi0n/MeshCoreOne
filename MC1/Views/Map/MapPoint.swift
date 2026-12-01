import CoreLocation

struct MapPoint: Identifiable, Equatable {
  let id: UUID
  let coordinate: CLLocationCoordinate2D
  let pinStyle: PinStyle
  let label: String?
  let isClusterable: Bool

  enum PinStyle: String, Hashable {
    case contactChat
    case contactRepeater
    case contactRoom
    case contactSensor
    case repeater
    case repeaterRingBlue
    case repeaterRingGreen
    case repeaterRingWhite
    case repeaterHop
    case pointA
    case pointB
    case crosshair
    case obstruction
    case badge
    case droppedPin
    /// A sampled node location report: a small neutral dot threaded onto the
    /// history trail. Center-anchored, unlike the bottom-anchored teardrops.
    case locationFix
    /// The node's most recent location report: the emphasized hero teardrop that
    /// caps the trail.
    case locationFixLatest
    /// A known repeater on the Live Map: a small center-anchored dot, no teardrop.
    case repeaterDot
    /// The repeater dot whose detail sheet is open: the same dot, larger.
    case repeaterDotSelected
    /// This radio on the Live Map: a center-anchored cyan dot, no teardrop.
    case radioDot

    var isCenterAnchored: Bool {
      switch self {
      case .crosshair, .obstruction, .locationFix, .repeaterDot, .repeaterDotSelected, .radioDot:
        true
      default:
        false
      }
    }

    /// Small center-anchored markers whose visual size is under 44 pt still select from a tap within that target.
    var usesExpandedHitTarget: Bool {
      switch self {
      case .locationFix, .repeaterDot, .repeaterDotSelected:
        true
      default:
        false
      }
    }
  }

  let hopIndex: Int?
  let badgeText: String?

  static func == (lhs: MapPoint, rhs: MapPoint) -> Bool {
    lhs.id == rhs.id
      && lhs.coordinate.latitude == rhs.coordinate.latitude
      && lhs.coordinate.longitude == rhs.coordinate.longitude
      && lhs.pinStyle == rhs.pinStyle
      && lhs.label == rhs.label
      && lhs.isClusterable == rhs.isClusterable
      && lhs.hopIndex == rhs.hopIndex
      && lhs.badgeText == rhs.badgeText
  }
}
