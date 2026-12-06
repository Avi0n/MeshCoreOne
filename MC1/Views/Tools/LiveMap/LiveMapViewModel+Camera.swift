import CoreLocation
import MapKit
import MC1Services

extension LiveMapViewModel {
  static let radioSpan: CLLocationDegrees = 0.2

  func center(on coordinate: CLLocationCoordinate2D) {
    setCamera(MKCoordinateRegion(
      center: coordinate,
      span: MKCoordinateSpan(latitudeDelta: Self.radioSpan, longitudeDelta: Self.radioSpan)
    ))
  }

  /// Centers on the radio the first time its location is known, unless the repeaters are already framed
  /// or the user has already moved the camera.
  func frameRadioIfNeeded(at coordinate: CLLocationCoordinate2D?) {
    guard !hasFramedRadio, !hasFramedRepeaters, !isCameraUserMoved, let coordinate else { return }
    hasFramedRadio = true
    center(on: coordinate)
  }

  /// Fits every repeater dot and the radio the first time any repeater is placed,
  /// unless the user has already moved the camera.
  func frameRepeatersIfNeeded() {
    let pins = nodeIndex.repeaterPins
    guard !hasFramedRepeaters, !pins.isEmpty else { return }
    hasFramedRepeaters = true
    guard !isCameraUserMoved else { return }
    fit(pins.map(\.coordinate) + [radioLocation].compactMap(\.self))
  }

  /// Fits the selected packet's routes.
  func frameSelection() {
    guard let region = Self.coordinates(of: selectedRoutes).boundingRegion() else { return }
    setCamera(region)
  }

  /// Fits this radio and every shown route; with nothing placed, centers on the radio.
  func frameTraffic() {
    let shown = arrivals.filter { !isHidden($0.payloadType) }
    fit(Self.coordinates(of: shown.map(route(for:))) + [radioLocation].compactMap(\.self))
  }

  /// Fits the coordinates; with nothing spread beyond one spot, centers on the radio, or on that spot without one.
  private func fit(_ coordinates: [CLLocationCoordinate2D]) {
    let anchorLocation = radioLocation
    let unique = MapCameraFit.deduplicated(coordinates, excluding: anchorLocation)
    let anchor: MapCameraFit.AnchorMode = anchorLocation.map { .soft($0, includeInRegion: true) } ?? .none
    guard let result = MapCameraFit.fit(unique, anchor: anchor) else { return }

    // Coordinates that place nothing beyond one spot would zoom to street level.
    let inliers = result.inlierCoordinates
    let isSpread = inliers.dropFirst().contains {
      $0.latitude != inliers[0].latitude || $0.longitude != inliers[0].longitude
    }
    if isSpread {
      setCamera(result.region)
    } else if let spot = inliers.first ?? anchorLocation {
      center(on: spot)
    }

    if result.hasExcludedOutliers, isWorkspaceActive {
      setOutlierNotice(MapOutlierNotice(
        excludedCount: result.excludedCount,
        fullRegion: result.fullRegion
      ))
    }
  }

  private static func coordinates(of routes: [LiveMapRoute]) -> [CLLocationCoordinate2D] {
    routes.flatMap { route in
      route.segments.flatMap { [$0.from, $0.to] } + [route.arrival].compactMap(\.self)
    }
  }
}
