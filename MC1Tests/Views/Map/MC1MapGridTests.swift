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
  func `grid layers insert below the path casing`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let ids = try #require(host.mapView.style).layers.map(\.identifier)
    let casing = try #require(ids.firstIndex(of: MapLayerID.gridCasing))
    let stroke = try #require(ids.firstIndex(of: MapLayerID.gridStroke))
    let labels = try #require(ids.firstIndex(of: MapLayerID.gridLabels))
    let anchor = try #require(ids.firstIndex(of: MapLayerID.lineLOSCasing))
    #expect(casing < stroke)
    #expect(stroke < labels)
    #expect(labels < anchor)
  }

  @Test
  func `turning the grid off hides the layers and turning it on shows them`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let style = try #require(host.mapView.style)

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
    #expect(host.coordinator.gridPad != nil)
  }

  @Test
  func `reloading the style keeps the grid under the path casing`() async throws {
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
    host.coordinator.refreshGridShape(mapView: host.mapView)

    let style = try #require(host.mapView.style)
    let ids = style.layers.map(\.identifier)
    let labels = try #require(ids.firstIndex(of: MapLayerID.gridLabels))
    let anchor = try #require(ids.firstIndex(of: MapLayerID.lineLOSCasing))
    #expect(labels < anchor)
    #expect(style.layer(withIdentifier: MapLayerID.gridCasing)?.isVisible == true)
    #expect(host.coordinator.lastAppliedShowsGrid == true)
  }

  @Test
  func `paint follows light dark offline satellite topo and high contrast`() async throws {
    let host = try await Host(showsGrid: true)
    defer { host.close() }
    let style = try #require(host.mapView.style)

    try expectPaint(
      host: host,
      style: style,
      dark: false,
      offline: false,
      mapStyle: .standard,
      highContrast: false,
      darkPalette: false,
      strokeOpacity: 0.55
    )
    try expectPaint(
      host: host,
      style: style,
      dark: true,
      offline: false,
      mapStyle: .standard,
      highContrast: false,
      darkPalette: true,
      strokeOpacity: 0.4
    )
    try expectPaint(
      host: host,
      style: style,
      dark: true,
      offline: true,
      mapStyle: .standard,
      highContrast: false,
      darkPalette: false,
      strokeOpacity: 0.55
    )
    try expectPaint(
      host: host,
      style: style,
      dark: true,
      offline: false,
      mapStyle: .satellite,
      highContrast: false,
      darkPalette: false,
      strokeOpacity: 0.55
    )
    try expectPaint(
      host: host,
      style: style,
      dark: true,
      offline: false,
      mapStyle: .topo,
      highContrast: false,
      darkPalette: false,
      strokeOpacity: 0.55
    )
    try expectPaint(
      host: host,
      style: style,
      dark: false,
      offline: false,
      mapStyle: .standard,
      highContrast: true,
      darkPalette: false,
      strokeOpacity: 0.8
    )
    try expectPaint(
      host: host,
      style: style,
      dark: true,
      offline: false,
      mapStyle: .standard,
      highContrast: true,
      darkPalette: true,
      strokeOpacity: 0.7
    )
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

  private func expectPaint(
    host: Host,
    style: MLNStyle,
    dark: Bool,
    offline: Bool,
    mapStyle: MapStyleSelection,
    highContrast: Bool,
    darkPalette: Bool,
    strokeOpacity: Double
  ) throws {
    host.coordinator.currentIsDarkMode = dark
    host.coordinator.currentIsOffline = offline
    host.coordinator.currentMapStyle = mapStyle
    host.coordinator.currentIsHighContrast = highContrast
    host.coordinator.applyGridPaint(style: style)

    let casing = try #require(style.layer(withIdentifier: MapLayerID.gridCasing) as? MLNLineStyleLayer)
    let stroke = try #require(style.layer(withIdentifier: MapLayerID.gridStroke) as? MLNLineStyleLayer)
    let opacity = try #require(constantNumber(stroke.lineOpacity))
    #expect(abs(opacity - strokeOpacity) < 0.001)
    #expect(isDarkCasing(casing.lineColor) == darkPalette)
    #expect(host.coordinator.lastAppliedGridPaletteKey == host.coordinator.currentGridPaletteKey)
  }

  private func constantNumber(_ expression: NSExpression) -> Double? {
    if let number = expression.constantValue as? NSNumber {
      return number.doubleValue
    }
    if let value = expression.constantValue as? Double {
      return value
    }
    return nil
  }

  private func isDarkCasing(_ expression: NSExpression) -> Bool {
    guard let color = expression.constantValue as? UIColor else { return false }
    var white: CGFloat = 0
    var alpha: CGFloat = 0
    guard color.getWhite(&white, alpha: &alpha) else { return false }
    return abs(white - 0.06) < 0.02 && alpha > 0.9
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
        coordinator.refreshGridShape(mapView: mapView)
      }
    }

    func close() {
      mapView.removeFromSuperview()
      window.isHidden = true
      try? FileManager.default.removeItem(at: styleURL)
    }
  }
}
