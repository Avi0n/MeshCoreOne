import CoreLocation
import MapLibre
@testable import MC1
import Testing
import UIKit

@Suite("MapNameLabelVisibility")
@MainActor
struct MapNameLabelVisibilityTests {
  @Test
  func `hidden preference makes the name-label layer not visible`() {
    let layer = Self.configuredLayer(showLabels: false)
    #expect(layer.isVisible == false)
  }

  @Test
  func `shown preference makes the name-label layer visible`() {
    let layer = Self.configuredLayer(showLabels: true)
    #expect(layer.isVisible == true)
  }

  @Test
  func `managed style images are not evicted`() {
    let coordinator = MC1MapView.Coordinator()
    let mapView = coordinator.mapView
    #expect(coordinator.mapView(mapView, shouldRemoveStyleImage: "label-Alice") == false)
    #expect(coordinator.mapView(mapView, shouldRemoveStyleImage: "pin-repeater") == false)
    #expect(coordinator.mapView(mapView, shouldRemoveStyleImage: "pill-bg") == false)
    #expect(coordinator.mapView(mapView, shouldRemoveStyleImage: "osm-sprite") == true)
  }

  @Test
  func `rebuilt label layer keeps hidden preference after style reload`() async throws {
    let coordinator = MC1MapView.Coordinator()
    let mapView = coordinator.mapView
    mapView.delegate = coordinator
    coordinator.currentShowLabels = false
    coordinator.currentPoints = [
      MapPoint(
        id: UUID(),
        coordinate: CLLocationCoordinate2D(latitude: 45.5, longitude: -122.6),
        pinStyle: .contactChat,
        label: "Alice",
        isClusterable: true,
        hopIndex: nil,
        badgeText: nil
      )
    ]

    let styleURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("map-style-\(UUID().uuidString).json")
    try #"{"version":8,"sources":{},"layers":[]}"#.write(to: styleURL, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: styleURL) }

    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
    mapView.frame = window.bounds
    window.addSubview(mapView)
    window.makeKeyAndVisible()
    defer {
      mapView.removeFromSuperview()
      window.isHidden = true
    }

    mapView.styleURL = styleURL

    try await waitUntil("MapLibre finished loading local style") {
      coordinator.isStyleLoaded && mapView.style != nil
    }

    coordinator.syncStyleLayersIfReady(in: mapView)

    let nameLayer = try #require(
      mapView.style?.layer(withIdentifier: MapLayerID.nameLabels) as? MLNSymbolStyleLayer
    )
    #expect(coordinator.lastAppliedShowLabels == false)
    #expect(nameLayer.isVisible == false)
  }

  private static func configuredLayer(showLabels: Bool) -> MLNSymbolStyleLayer {
    let coordinator = MC1MapView.Coordinator()
    coordinator.currentShowLabels = showLabels
    let source = MLNShapeSource(identifier: "probe-points", features: [], options: nil)
    let layer = MLNSymbolStyleLayer(identifier: "probe-name-labels", source: source)
    coordinator.configureNameLabelLayer(layer)
    return layer
  }
}
