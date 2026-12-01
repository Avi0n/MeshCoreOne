import CoreLocation
import MapLibre
import SwiftUI

/// Projects coordinates to overlay points from the live map view. Only the overlay
/// reads `version`, so map frames during a pan re-render the overlay and nothing else.
@Observable
@MainActor
final class LiveMapProjector {
  private struct CameraState: Equatable {
    let latitude: Double
    let longitude: Double
    let zoom: Double
    let direction: Double
    let pitch: Double
    let size: CGSize
    let contentInset: UIEdgeInsets
  }

  private(set) var version = 0
  @ObservationIgnored private weak var mapView: MLNMapView?
  @ObservationIgnored private var camera: CameraState?

  /// Called after every rendered map frame; bumps `version` only when the camera, size, or inset changed.
  func update(from mapView: MLNMapView) {
    self.mapView = mapView
    let state = CameraState(
      latitude: mapView.centerCoordinate.latitude,
      longitude: mapView.centerCoordinate.longitude,
      zoom: mapView.zoomLevel,
      direction: mapView.direction,
      pitch: mapView.camera.pitch,
      size: mapView.bounds.size,
      contentInset: mapView.contentInset
    )
    guard state != camera else { return }
    camera = state
    version &+= 1
  }

  func point(for coordinate: CLLocationCoordinate2D) -> CGPoint? {
    guard let mapView else { return nil }
    return mapView.convert(coordinate, toPointTo: mapView)
  }

  /// The map's heading in degrees, for placing sounds relative to what is on screen.
  var direction: CLLocationDirection {
    mapView?.direction ?? 0
  }
}
