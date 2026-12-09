import CoreLocation
import MapLibre
@testable import MC1
import Testing
import UIKit

@Suite("MC1 map grid", .serialized)
@MainActor
struct MC1MapGridTests {
  private static let mercatorLimit = 85.051129

  @Test
  func `MC1MapView defaults showsGrid to false`() {
    let view = MC1MapView(
      points: [],
      lines: [],
      mapStyle: .standard,
      showLabels: false,
      showsUserLocation: false,
      isInteractive: false,
      showsScale: false,
      cameraRegion: .constant(nil),
      cameraRegionVersion: 0,
      onPointTap: nil,
      onMapTap: nil,
      onCameraRegionChange: nil
    )
    #expect(view.showsGrid == false)
  }

  @Test
  func `grid layers insert below the overlay base anchor`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let ids = try #require(host.mapView.style).layers.map(\.identifier)
    let casing = try #require(ids.firstIndex(of: MapLayerID.gridCasing))
    let stroke = try #require(ids.firstIndex(of: MapLayerID.gridStroke))
    let labels = try #require(ids.firstIndex(of: MapLayerID.gridLabels))
    let anchor = try #require(ids.firstIndex(of: MapLayerID.overlayBaseAnchor))
    #expect(casing < stroke)
    #expect(stroke < labels)
    #expect(labels < anchor)
  }

  @Test
  func `turning the grid off hides the layers and turning it on reuses or rebuilds`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let style = try #require(host.mapView.style)
    let initialPad = try #require(host.coordinator.gridPad)

    host.coordinator.currentShowsGrid = false
    host.coordinator.syncStyleLayersIfReady(in: host.mapView)
    #expect(style.layer(withIdentifier: MapLayerID.gridCasing)?.isVisible == false)
    #expect(style.layer(withIdentifier: MapLayerID.gridStroke)?.isVisible == false)
    #expect(style.layer(withIdentifier: MapLayerID.gridLabels)?.isVisible == false)
    #expect(host.coordinator.lastAppliedShowsGrid == false)

    host.coordinator.currentShowsGrid = true
    host.coordinator.syncStyleLayersIfReady(in: host.mapView)
    #expect(style.layer(withIdentifier: MapLayerID.gridCasing)?.isVisible == true)
    #expect(style.layer(withIdentifier: MapLayerID.gridStroke)?.isVisible == true)
    #expect(style.layer(withIdentifier: MapLayerID.gridLabels)?.isVisible == true)
    #expect(host.coordinator.lastAppliedShowsGrid == true)
    #expect(host.coordinator.gridPad == initialPad)

    host.mapView.setCenter(CLLocationCoordinate2D(latitude: 37.77, longitude: -122.42), zoomLevel: 8, animated: false)
    host.coordinator.syncGrid(in: host.mapView)
    #expect(host.coordinator.gridPad != initialPad)
  }

  @Test
  func `reloading the style keeps the grid under the overlay base anchor`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let reloaded = FileManager.default.temporaryDirectory
      .appendingPathComponent("map-grid-reload-\(UUID().uuidString).json")
    try #"{"version":8,"sources":{},"layers":[]}"#.write(to: reloaded, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: reloaded) }

    host.coordinator.isStyleLoaded = false
    host.mapView.styleURL = reloaded
    try await waitUntil("MapLibre finished reloading the local style") {
      host.coordinator.isStyleLoaded && host.mapView.style != nil
    }
    host.mapView.setCenter(CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33), zoomLevel: 8, animated: false)
    host.coordinator.syncGrid(in: host.mapView)

    let style = try #require(host.mapView.style)
    let ids = style.layers.map(\.identifier)
    let labels = try #require(ids.firstIndex(of: MapLayerID.gridLabels))
    let anchor = try #require(ids.firstIndex(of: MapLayerID.overlayBaseAnchor))
    #expect(labels < anchor)
    #expect(style.layer(withIdentifier: MapLayerID.gridCasing)?.isVisible == true)
    #expect(host.coordinator.lastAppliedShowsGrid == true)
  }

  @Test(arguments: [
    (false, false, MapStyleSelection.standard, false, false, 0.55),
    (true, false, MapStyleSelection.standard, false, true, 0.4),
    (true, true, MapStyleSelection.standard, false, false, 0.55),
    (true, false, MapStyleSelection.satellite, false, false, 0.55),
    (true, false, MapStyleSelection.topo, false, false, 0.55),
    (false, false, MapStyleSelection.standard, true, false, 0.8),
    (true, false, MapStyleSelection.standard, true, true, 0.7),
  ])
  func `palette follows basemap style offline state and high contrast`(
    _ isDarkMode: Bool,
    _ isOffline: Bool,
    _ mapStyle: MapStyleSelection,
    _ isHighContrast: Bool,
    _ expectedDarkBasemap: Bool,
    _ expectedStrokeOpacity: Double
  ) {
    let usesDark = mapStyle.usesDarkBasemap(isDarkMode: isDarkMode, isOffline: isOffline)
    #expect(usesDark == expectedDarkBasemap)
    let palette = MC1MapView.Coordinator.GridPalette(
      isDarkBasemap: usesDark,
      isHighContrast: isHighContrast
    )
    #expect(abs(palette.strokeOpacity - expectedStrokeOpacity) < 0.001)
    #expect(palette.casingColor == (expectedDarkBasemap ? UIColor(white: 0.06, alpha: 1.0) : .white))
  }

  @Test
  func `applyGridPaint updates grid layer opacity and tracks lastAppliedGridPalette`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let style = try #require(host.mapView.style)

    let darkPalette = MC1MapView.Coordinator.GridPalette(isDarkBasemap: true, isHighContrast: true)
    host.coordinator.currentGridPalette = darkPalette
    host.coordinator.syncStyleLayersIfReady(in: host.mapView)

    let stroke = try #require(style.layer(withIdentifier: MapLayerID.gridStroke) as? MLNLineStyleLayer)
    let opacity = try #require((stroke.lineOpacity.constantValue as? NSNumber)?.doubleValue)
    #expect(abs(opacity - 0.7) < 0.001)
    #expect(host.coordinator.lastAppliedGridPalette == darkPalette)
  }

  @Test
  func `a bounds size change refreshes the grid shape`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    #expect(host.coordinator.gridPad != nil)
    host.coordinator.gridPad = nil
    host.mapView.frame = CGRect(x: 0, y: 0, width: 480, height: 200)
    host.mapView.layoutIfNeeded()
    #expect(host.coordinator.gridPad != nil)
  }

  @Test
  func `world lines clamp to the Mercator limit and subdivide a full span`() {
    let coordinator = MC1MapView.Coordinator()
    let northern = MaidenheadGrid.Line(
      startLatitude: 90,
      startLongitude: -180,
      endLatitude: 90,
      endLongitude: 180
    )
    let northCoords = coordinator.coordinates(for: northern)
    #expect(northCoords.map(\.longitude) == [-180, -90, 0, 90, 180])
    #expect(northCoords.allSatisfy { abs($0.latitude - Self.mercatorLimit) < 0.000_001 })

    let southern = MaidenheadGrid.Line(
      startLatitude: -90,
      startLongitude: 180,
      endLatitude: -90,
      endLongitude: -180
    )
    let southCoords = coordinator.coordinates(for: southern)
    #expect(southCoords.map(\.longitude) == [180, 90, 0, -90, -180])
    #expect(southCoords.allSatisfy { abs($0.latitude + Self.mercatorLimit) < 0.000_001 })

    let inside = MaidenheadGrid.Line(
      startLatitude: 90,
      startLongitude: -179.9,
      endLatitude: -90,
      endLongitude: 179.9
    )
    let insideCoords = coordinator.coordinates(for: inside)
    #expect(insideCoords.count == 2)
    #expect(abs(insideCoords[0].latitude - Self.mercatorLimit) < 0.000_001)
    #expect(abs(insideCoords[1].latitude + Self.mercatorLimit) < 0.000_001)
    #expect(insideCoords[0].longitude == -179.9)
    #expect(insideCoords[1].longitude == 179.9)
  }

  @MainActor
  private final class Host {
    let coordinator = MC1MapView.Coordinator()
    let mapView: MLNMapView
    let window: UIWindow
    private let styleURL: URL

    init(showsGrid: Bool, size: CGSize = CGSize(width: 320, height: 320)) async throws {
      mapView = coordinator.mapView
      mapView.delegate = coordinator
      coordinator.currentShowsGrid = showsGrid
      coordinator.currentMapStyle = .standard
      styleURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("map-grid-\(UUID().uuidString).json")
      try #"{"version":8,"sources":{},"layers":[]}"#.write(to: styleURL, atomically: true, encoding: .utf8)
      window = UIWindow(frame: CGRect(origin: .zero, size: size))
      mapView.frame = window.bounds
      window.addSubview(mapView)
      window.makeKeyAndVisible()
      mapView.styleURL = styleURL
      try await waitUntil("MapLibre finished loading local style") {
        self.coordinator.isStyleLoaded && self.mapView.style != nil
      }
      mapView.setCenter(CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33), zoomLevel: 8, animated: false)
      if showsGrid {
        coordinator.syncGrid(in: mapView)
      }
    }

    func close() {
      mapView.removeFromSuperview()
      window.isHidden = true
      try? FileManager.default.removeItem(at: styleURL)
    }
  }
}
