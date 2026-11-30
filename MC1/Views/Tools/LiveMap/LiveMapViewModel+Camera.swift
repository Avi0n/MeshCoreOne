import CoreLocation
import MapKit
import MC1Services

/// Camera framing and the viewport handoff between map renderers. Crossing the
/// paired-or-sheet threshold builds a new map, and the newest ready renderer owns
/// the viewport so an old map tearing down cannot overwrite it.
extension LiveMapViewModel {
  static let radioSpan: CLLocationDegrees = 0.2

  /// The radio's own position when it has one, otherwise the phone's.
  static func radioLocation(device: DeviceDTO?, phone: CLLocation?) -> CLLocationCoordinate2D? {
    if let device, device.hasLocation {
      return CLLocationCoordinate2D(latitude: device.latitude, longitude: device.longitude)
    }
    return phone?.coordinate
  }

  func center(on coordinate: CLLocationCoordinate2D) {
    setCamera(MKCoordinateRegion(
      center: coordinate,
      span: MKCoordinateSpan(latitudeDelta: Self.radioSpan, longitudeDelta: Self.radioSpan)
    ))
  }

  /// Centers on the radio the first time its location is known, unless the repeaters are already framed.
  func frameRadioIfNeeded(at coordinate: CLLocationCoordinate2D?) {
    guard !hasFramedRadio, !hasFramedRepeaters, let coordinate else { return }
    hasFramedRadio = true
    center(on: coordinate)
  }

  /// Fits every repeater dot and the radio the first time any repeater is placed.
  func frameRepeatersIfNeeded() {
    guard !hasFramedRepeaters, !repeaterPins.pins.isEmpty else { return }
    hasFramedRepeaters = true
    fit(repeaterPins.pins.map(\.coordinate) + [radioLocation].compactMap(\.self))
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
    // Coordinates that place nothing beyond one spot would zoom to street level.
    let isSpread = coordinates.dropFirst().contains {
      $0.latitude != coordinates[0].latitude || $0.longitude != coordinates[0].longitude
    }
    if isSpread, let region = coordinates.boundingRegion() {
      setCamera(region)
    } else if let spot = radioLocation ?? coordinates.first {
      center(on: spot)
    }
  }

  private static func coordinates(of routes: [LiveMapRoute]) -> [CLLocationCoordinate2D] {
    routes.flatMap { route in
      route.segments.flatMap { [$0.from, $0.to] } + [route.arrival].compactMap(\.self)
    }
  }

  func mountMapRenderer(_ id: UUID) {
    mapRenderers.removeAll { $0 == id }
    mapRenderers.append(id)
  }

  func unmountMapRenderer(_ id: UUID) {
    mapRenderers.removeAll { $0 == id }
  }

  func viewportReady(renderer id: UUID) {
    guard mapRenderers.last == id else { return }
    viewportRendererID = id
  }

  func captureViewport(_ snapshot: MapViewportSnapshot, renderer id: UUID) {
    guard viewportRendererID == id else { return }
    viewport = snapshot
  }
}
