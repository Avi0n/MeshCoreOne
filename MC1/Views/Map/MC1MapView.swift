import MapKit
import MapLibre
import OSLog
import SwiftUI

private let logger = Logger(subsystem: "com.mc1", category: "MapPins")

struct MC1MapView: UIViewRepresentable {
  @Environment(\.mapColorSchemePreference) private var mapColorSchemePreference
  @Environment(\.colorScheme) private var colorScheme

  // Data
  let points: [MapPoint]
  let lines: [MapLine]
  let mapStyle: MapStyleSelection
  var isOffline: Bool = false

  private var basemapIsDark: Bool {
    resolvedMapIsDark(preference: mapColorSchemePreference, colorScheme: colorScheme)
  }

  // Configuration
  let showLabels: Bool
  var clusteringEnabled: Bool = true
  let showsUserLocation: Bool
  let isInteractive: Bool
  let showsScale: Bool
  var isNorthLocked: Bool = false

  // Camera
  @Binding var cameraRegion: MKCoordinateRegion?
  let cameraRegionVersion: Int
  var fitPadding: UIEdgeInsets = .zero
  /// Live UI covering the map (such as a bottom sheet); excluded from every camera move, not just fits.
  var obscuredInsets: UIEdgeInsets = .zero
  /// When set, the MapLibre logo and attribution sit this far above the safe-area bottom so overlay chrome does not cover them.
  var legalOrnamentBottomMargin: CGFloat?

  // A point ID and version reproject programmatic selection after camera changes.
  // Retained callers can update the anchor without changing logical selection.
  var selectionRequestID: UUID?
  var selectionRequestVersion: Int = 0

  var viewportSnapshotProvider: (() -> MapViewportSnapshot?)?
  var onViewportReady: (() -> Void)?
  var onViewportCapture: ((MapViewportSnapshot) -> Void)?

  // Output callbacks
  let onPointTap: ((MapPoint, CGPoint) -> Void)?
  var onSelectionProjection: ((MapPoint, CGPoint) -> Void)?
  let onMapTap: ((CLLocationCoordinate2D) -> Void)?
  var onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
  let onCameraRegionChange: ((MKCoordinateRegion) -> Void)?
  var onMapGeometryChange: ((MLNMapView) -> Void)?

  /// Optional features
  var isStyleLoaded: Binding<Bool> = .constant(true)

  /// Reports whether the camera is currently centered on the user's location.
  var isCenteredOnUser: Binding<Bool> = .constant(false)

  func makeCoordinator() -> Coordinator {
    OfflineMapNetwork.configureIfNeeded()
    return Coordinator()
  }

  func makeUIView(context: Context) -> MLNMapView {
    let mapView = context.coordinator.mapView
    mapView.delegate = context.coordinator

    mapView.showsUserLocation = showsUserLocation
    mapView.compassViewPosition = .topRight
    mapView.compassViewMargins = OrnamentLayout.compassMargins
    mapView.attributionButtonPosition = .bottomLeft
    Self.applyOrnamentMargins(to: mapView, bottomClearance: legalOrnamentBottomMargin)

    if showsScale {
      mapView.showsScale = true
    }

    if !isInteractive {
      mapView.isScrollEnabled = false
      mapView.isZoomEnabled = false
      mapView.isRotateEnabled = false
      mapView.isPitchEnabled = false
      mapView.compassView.isHidden = true
      context.coordinator.scrollWheelZoomGesture.isEnabled = false
    }

    // Disable quick-zoom (tap-then-hold-drag) gesture
    mapView.gestureRecognizers?
      .compactMap { $0 as? UILongPressGestureRecognizer }
      .filter { $0.numberOfTapsRequired == 1 && $0.minimumPressDuration == 0 }
      .forEach { $0.isEnabled = false }

    // Tap gesture for feature queries
    let tap = UITapGestureRecognizer(
      target: context.coordinator,
      action: #selector(Coordinator.handleTap(_:))
    )
    tap.delegate = context.coordinator
    mapView.addGestureRecognizer(tap)

    // Long-press gesture for dropping a pin at the pressed coordinate
    let longPress = UILongPressGestureRecognizer(
      target: context.coordinator,
      action: #selector(Coordinator.handleLongPress(_:))
    )
    longPress.delegate = context.coordinator
    mapView.addGestureRecognizer(longPress)

    return mapView
  }

  static func dismantleUIView(_ mapView: MLNMapView, coordinator: Coordinator) {
    coordinator.captureViewport()
    coordinator.isDismantled = true
    coordinator.pendingRegionTask?.cancel()
    mapView.delegate = nil
  }

  func updateUIView(_ mapView: MLNMapView, context: Context) {
    let coordinator = context.coordinator
    coordinator.isUpdatingFromSwiftUI = true
    defer { coordinator.isUpdatingFromSwiftUI = false }

    // Refresh callbacks
    coordinator.onPointTap = onPointTap
    coordinator.onSelectionProjection = onSelectionProjection
    coordinator.onMapTap = onMapTap
    coordinator.onMapLongPress = onMapLongPress
    coordinator.onCameraRegionChange = onCameraRegionChange
    coordinator.onMapGeometryChange = onMapGeometryChange
    coordinator.viewportSnapshotProvider = viewportSnapshotProvider
    coordinator.onViewportReady = onViewportReady
    coordinator.onViewportCapture = onViewportCapture
    coordinator.currentNorthLocked = isNorthLocked
    coordinator.setIsStyleLoaded = { isStyleLoaded.wrappedValue = $0 }
    coordinator.setIsCenteredOnUser = { isCenteredOnUser.wrappedValue = $0 }
    coordinator.currentPoints = points
    coordinator.currentLines = lines
    // Set before the styleURL below: a theme switch changes the styleURL and triggers
    // a reload, so didFinishLoading -> renderAll must already see the new theme.
    coordinator.currentIsDarkMode = basemapIsDark
    coordinator.currentClusteringEnabled = clusteringEnabled

    // Style URL change — compare against our tracked value, not mapView.styleURL
    // which MapLibre may transiently nil during layout/rotation.
    let newStyleURL = mapStyle.styleURL(isDarkMode: basemapIsDark, isOffline: isOffline)
    if coordinator.lastAppliedStyleURL != newStyleURL {
      coordinator.lastAppliedStyleURL = newStyleURL
      coordinator.isStyleLoaded = false
      mapView.styleURL = newStyleURL
    }
    coordinator.currentMapStyle = mapStyle

    // User location
    if mapView.showsUserLocation != showsUserLocation {
      mapView.showsUserLocation = showsUserLocation
    }

    // North lock
    if isInteractive {
      mapView.isRotateEnabled = !isNorthLocked
      if isNorthLocked, mapView.direction != 0 {
        mapView.setDirection(0, animated: true)
      }
    }

    // Update data layers (only when style is loaded and not mid-gesture).
    // Compare against lastApplied* so updates arriving during a gesture
    // are applied once the gesture ends.
    if coordinator.isStyleLoaded, !coordinator.isUserInteracting {
      if coordinator.lastAppliedMapStyle != mapStyle {
        coordinator.updateRasterLayerVisibility(mapView: mapView)
        coordinator.lastAppliedMapStyle = mapStyle
      }
      if coordinator.lastAppliedPoints != points
        || coordinator.lastAppliedClusteringEnabled != clusteringEnabled {
        coordinator.currentClusteringEnabled = clusteringEnabled
        coordinator.updatePointSource(mapView: mapView)
        coordinator.lastAppliedPoints = points
        coordinator.lastAppliedClusteringEnabled = clusteringEnabled
      }
      if coordinator.lastAppliedLines != lines {
        coordinator.updateLineSource(mapView: mapView)
        coordinator.lastAppliedLines = lines
      }
      if coordinator.currentShowLabels != showLabels {
        coordinator.currentShowLabels = showLabels
        coordinator.updateLabelVisibility(mapView: mapView, showLabels: showLabels)
      }
    }

    Self.applyOrnamentMargins(to: mapView, bottomClearance: legalOrnamentBottomMargin)

    // The inset applies first so a restored viewport and a new camera command center in it.
    if obscuredInsets != .zero {
      mapView.automaticallyAdjustsContentInset = false
      if mapView.contentInset != obscuredInsets {
        mapView.setContentInset(
          obscuredInsets,
          animated: coordinator.hasAppliedCameraCommandInRenderer,
          completionHandler: nil
        )
      }
    } else if !mapView.automaticallyAdjustsContentInset {
      mapView.automaticallyAdjustsContentInset = true
      if mapView.contentInset != .zero {
        mapView.setContentInset(
          .zero,
          animated: coordinator.hasAppliedCameraCommandInRenderer,
          completionHandler: nil
        )
      }
    }

    // Camera region (version-number pattern)
    coordinator.restoreViewportIfNeeded()
    updateCameraRegion(in: mapView, coordinator: coordinator)

    // Programmatic selection (version-number pattern). Runs once per bump, after the
    // camera update so the projection reads the just-applied camera. Dispatched async
    // so it never mutates SwiftUI state during this representable update, matching how
    // `onCameraRegionChange` defers its write-back.
    if coordinator.isStyleLoaded,
       coordinator.lastAppliedSelectionVersion != selectionRequestVersion {
      coordinator.lastAppliedSelectionVersion = selectionRequestVersion
      if let id = selectionRequestID,
         let point = coordinator.currentPoints.first(where: { $0.id == id }) {
        DispatchQueue.main.async {
          guard !coordinator.isDismantled,
                coordinator.lastAppliedSelectionVersion == selectionRequestVersion else { return }
          coordinator.selectPoint(point, isProgrammatic: true)
        }
      }
    }
  }

  /// Maximum absolute latitude MapLibre's `mbgl::LatLng` accepts; it throws an
  /// uncaught `std::domain_error` (aborting the app) for any value beyond ±90.
  private static let latitudeLimit = 90.0

  static func selectionBounds(in mapView: MLNMapView, padding: CGFloat) -> MLNCoordinateBounds? {
    guard mapView.bounds.width > padding * 2, mapView.bounds.height > padding * 2 else { return nil }
    let selectionRect = mapView.bounds.insetBy(dx: padding, dy: padding)
    return mapView.convert(selectionRect, toCoordinateBoundsFrom: mapView)
  }

  func updateCameraRegion(in mapView: MLNMapView, coordinator: Coordinator) {
    if viewportSnapshotProvider != nil, !coordinator.isStyleLoaded { return }
    guard let region = cameraRegion, cameraRegionVersion != coordinator.lastAppliedRegionVersion else { return }

    guard CLLocationCoordinate2DIsValid(region.center) else {
      coordinator.lastAppliedRegionVersion = cameraRegionVersion
      return
    }

    // Corners are center ± span/2, so a non-finite span makes MapLibre's LatLng
    // constructor throw and abort the process — and the latitude clamp below can't
    // catch it because Swift's max/min propagate NaN. Skip the update when non-finite.
    guard region.span.latitudeDelta.isFinite,
          region.span.longitudeDelta.isFinite else {
      coordinator.lastAppliedRegionVersion = cameraRegionVersion
      return
    }

    let isInflated = mapView.window.map { mapView.bounds.height > $0.bounds.height * 1.5 } ?? false
    let canAnimate = viewportSnapshotProvider == nil || coordinator.hasAppliedCameraCommandInRenderer
    let animated = coordinator.lastAppliedRegionVersion > 0 && canAnimate && !isInflated
    coordinator.lastAppliedRegionVersion = cameraRegionVersion

    // Clamp latitude so a near-pole center can't push a corner past ±90 (another
    // LatLng abort). Longitude is left unclamped because MapLibre wraps it.
    let limit = Self.latitudeLimit
    let bounds = MLNCoordinateBounds(
      sw: CLLocationCoordinate2D(
        latitude: max(-limit, region.center.latitude - region.span.latitudeDelta / 2),
        longitude: region.center.longitude - region.span.longitudeDelta / 2
      ),
      ne: CLLocationCoordinate2D(
        latitude: min(limit, region.center.latitude + region.span.latitudeDelta / 2),
        longitude: region.center.longitude + region.span.longitudeDelta / 2
      )
    )
    var padding = fitPadding
    if isInteractive {
      let insets = mapView.safeAreaInsets
      padding.top = max(padding.top, insets.top + 20)
      padding.left = max(padding.left, insets.left + 20)
    }

    if let windowSize = mapView.window?.bounds.size,
       mapView.bounds.height > windowSize.height * 1.5 {
      let centerLat = (bounds.sw.latitude + bounds.ne.latitude) / 2
      let centerLon = (bounds.sw.longitude + bounds.ne.longitude) / 2
      let latSpanMeters = abs(bounds.ne.latitude - bounds.sw.latitude) * 111_000
      let lonSpanMeters = abs(bounds.ne.longitude - bounds.sw.longitude) * 111_000
        * cos(centerLat * .pi / 180)

      let inset = mapView.contentInset
      let usableWidth = max(1, Double(windowSize.width) - Double(padding.left + padding.right + inset.left + inset.right))
      let usableHeight = max(1, Double(windowSize.height) - Double(padding.top + padding.bottom + inset.top + inset.bottom))

      let mppForLat = latSpanMeters / usableHeight
      let mppForLon = lonSpanMeters / usableWidth
      let requiredMPP = max(mppForLat, mppForLon)

      let currentMPP = mapView.metersPerPoint(atLatitude: centerLat)
      let targetZoom = mapView.zoomLevel + log2(currentMPP / requiredMPP)

      let pixelOffset = (Double(padding.top) - Double(padding.bottom)) / 2
      let offsetDeg = pixelOffset * requiredMPP / 111_000
      let center = CLLocationCoordinate2D(
        latitude: min(limit, max(-limit, centerLat + offsetDeg)),
        longitude: centerLon
      )

      mapView.setCenter(center, zoomLevel: targetZoom, animated: false)
    } else {
      mapView.setVisibleCoordinateBounds(
        bounds,
        edgePadding: padding,
        animated: animated,
        completionHandler: nil
      )
    }
    coordinator.didApplyCameraCommand()
  }

  enum OrnamentLayout {
    static let compassMargins = CGPoint(x: 8, y: 8)
    static let defaultLogoMargins = CGPoint(x: 8, y: 8)
    static let defaultAttributionMargins = CGPoint(x: 4, y: 30)
    static let clusterSpacing: CGFloat = 8

    static func logoMargins(bottomClearance: CGFloat?) -> CGPoint {
      guard let bottomClearance else { return defaultLogoMargins }
      return CGPoint(x: defaultLogoMargins.x, y: max(defaultLogoMargins.y, bottomClearance))
    }

    static func attributionMargins(bottomClearance: CGFloat?, logoWidth: CGFloat) -> CGPoint {
      guard let bottomClearance else { return defaultAttributionMargins }
      let y = max(defaultLogoMargins.y, bottomClearance)
      if logoWidth > 0 {
        return CGPoint(
          x: defaultLogoMargins.x + logoWidth + clusterSpacing,
          y: y
        )
      }
      let lift = max(0, y - defaultLogoMargins.y)
      return CGPoint(
        x: defaultAttributionMargins.x,
        y: defaultAttributionMargins.y + lift
      )
    }
  }

  private static func applyOrnamentMargins(to mapView: MLNMapView, bottomClearance: CGFloat?) {
    let logoWidth = mapView.logoView.image?.size.width ?? 0
    let logo = OrnamentLayout.logoMargins(bottomClearance: bottomClearance)
    let attribution = OrnamentLayout.attributionMargins(
      bottomClearance: bottomClearance,
      logoWidth: logoWidth
    )
    if mapView.logoViewMargins != logo {
      mapView.logoViewMargins = logo
    }
    if mapView.attributionButtonMargins != attribution {
      mapView.attributionButtonMargins = attribution
    }
  }
}

// MARK: - Coordinator

extension MC1MapView {
  @MainActor
  class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate, UIGestureRecognizerDelegate {
    /// A non-zero frame avoids MapLibre's zero-size Metal initialization.
    let mapView = MLNMapView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    let scrollWheelZoomGesture = UIPanGestureRecognizer()

    override init() {
      super.init()
      configureScrollWheelZoom()
    }

    // Callbacks
    var onPointTap: ((MapPoint, CGPoint) -> Void)?
    var onSelectionProjection: ((MapPoint, CGPoint) -> Void)?
    var onMapTap: ((CLLocationCoordinate2D) -> Void)?
    var onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
    var onCameraRegionChange: ((MKCoordinateRegion) -> Void)?
    var onMapGeometryChange: ((MLNMapView) -> Void)?
    var viewportSnapshotProvider: (() -> MapViewportSnapshot?)?
    var onViewportReady: (() -> Void)?
    var onViewportCapture: ((MapViewportSnapshot) -> Void)?
    var setIsStyleLoaded: ((Bool) -> Void)?
    var setIsCenteredOnUser: ((Bool) -> Void)?

    // State
    var isUserInteracting = false
    var isUpdatingFromSwiftUI = false
    var isStyleLoaded = false
    var isDismantled = false
    var hasInitializedViewport = false
    var hasAppliedCameraCommandInRenderer = false
    var currentNorthLocked = false
    var lastAppliedRegionVersion = 0
    var lastAppliedSelectionVersion = 0
    var pendingRegionTask: Task<Void, Never>?
    var currentShowLabels = true
    var currentClusteringEnabled = true
    var lastAppliedClusteringEnabled: Bool?
    /// The basemap theme in force, mirrored from the view so `renderAll` can pick the
    /// location-dot recency palette at style-load time. Kept current by `updateUIView`.
    var currentIsDarkMode = false
    var lastAppliedStyleURL: URL?
    var currentMapStyle: MapStyleSelection?
    var lastAppliedMapStyle: MapStyleSelection?
    var currentPoints: [MapPoint] = []
    var currentLines: [MapLine] = []
    var lastAppliedPoints: [MapPoint] = []
    var lastAppliedClusterablePoints: [MapPoint] = []
    var lastAppliedFixedPoints: [MapPoint] = []
    var lastAppliedLines: [MapLine] = []
    var clusterSource: MLNShapeSource?
    var fixedSource: MLNShapeSource?

    // MARK: - Style loading

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
      MapLabelLocalizer.localize(
        style.layers,
        languageCode: Bundle.main.preferredLocalizations.first ?? MapLabelLocalizer.defaultLanguageCode
      )
      isStyleLoaded = true
      restoreViewportIfNeeded()
      setIsStyleLoaded?(true)

      // Clear stale source/state references from the previous style.
      // Reset currentShowLabels to the new layer default (visible) so
      // updateUIView detects the mismatch and reapplies the user's preference.
      // A reload rebuilds the raster layers with isVisible == false, so clear
      // lastAppliedMapStyle to force updateUIView to re-apply the selected overlay.
      clusterSource = nil
      fixedSource = nil
      lastAppliedPoints = []
      lastAppliedClusterablePoints = []
      lastAppliedFixedPoints = []
      lastAppliedLines = []
      lastAppliedMapStyle = nil
      lastAppliedClusteringEnabled = nil
      currentShowLabels = true

      PinSpriteRenderer.renderAll(into: style, isDarkMode: currentIsDarkMode)
      style.performsPlacementTransitions = false
      setupRasterSources(style: style, mapView: mapView)
      setupLineLayers(style: style)

      updatePointSource(mapView: mapView)
      updateLineSource(mapView: mapView)
    }

    func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? {
      if let image = PinSpriteRenderer.image(named: imageName) {
        return image
      }
      logger.error("didFailToLoadImage: \(imageName)")
      return nil
    }

    func mapView(_ mapView: MLNMapView, shouldRemoveStyleImage imageName: String) -> Bool {
      !PinSpriteRenderer.shouldRetainStyleImage(imageName)
    }

    // MARK: - Region changes

    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
      reportMapGeometry()
    }

    private func reportMapGeometry() {
      guard !isDismantled, onMapGeometryChange != nil else { return }
      if isUpdatingFromSwiftUI {
        DispatchQueue.main.async { [weak self] in
          self?.reportMapGeometry()
        }
      } else {
        onMapGeometryChange?(mapView)
      }
    }

    func restoreViewportIfNeeded() {
      guard !isDismantled, isStyleLoaded, !hasInitializedViewport,
            let viewport = viewportSnapshotProvider?() else { return }
      viewport.apply(to: mapView, northLocked: currentNorthLocked)
      lastAppliedRegionVersion = viewport.appliedCameraCommandVersion
      hasInitializedViewport = true
      captureViewport()
    }

    func didApplyCameraCommand() {
      guard viewportSnapshotProvider != nil else { return }
      hasAppliedCameraCommandInRenderer = true
      hasInitializedViewport = true
      captureViewport()
    }

    func captureViewport() {
      guard !isDismantled, hasInitializedViewport else { return }
      onViewportReady?()
      onViewportCapture?(MapViewportSnapshot(
        mapView: mapView, appliedCameraCommandVersion: lastAppliedRegionVersion
      ))
    }

    private static let userGestureReasons: MLNCameraChangeReason = [
      .gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut,
      .gestureRotate, .gestureTilt, .gestureOneFingerZoom
    ]

    func mapViewRegionIsChanging(_ mapView: MLNMapView) {
      isUserInteracting = true
      captureViewport()
    }

    func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      // A user drag/zoom/rotate moves the camera off the user's location, so clear the
      // centered-on-user flag. Programmatic recenters keep it — the location button sets
      // it back to true when it centers the map.
      guard !reason.isDisjoint(with: Self.userGestureReasons) else { return }
      let report = setIsCenteredOnUser
      DispatchQueue.main.async { report?(false) }
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      isUserInteracting = false
      reportMapGeometry()
      let isUserGesture = !reason.isDisjoint(with: Self.userGestureReasons)
      if isUserGesture {
        userCameraDidChange()
      } else {
        captureViewport()
      }
    }

    func userCameraDidChange() {
      if viewportSnapshotProvider != nil, isStyleLoaded {
        hasInitializedViewport = true
      }
      captureViewport()
      guard !isUpdatingFromSwiftUI else { return }

      // Debounce: cancel previous pending write-back
      pendingRegionTask?.cancel()
      pendingRegionTask = Task {
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled else { return }
        let region = mapView.mlnRegion
        self.onCameraRegionChange?(region)
      }
    }

    // MARK: - Gesture recognizer delegate

    nonisolated func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      true
    }

    // MARK: - Tap handling

    /// Projects the callout anchor; retained callers handle re-projection separately
    /// so an old callback cannot restore a cleared selection.
    func selectPoint(_ mapPoint: MapPoint, isProgrammatic: Bool = false) {
      let pinScreenPos = mapView.convert(mapPoint.coordinate, toPointTo: mapView)
      let calloutAnchor = CGPoint(
        x: pinScreenPos.x,
        y: pinScreenPos.y - PinSpriteRenderer.calloutLift(for: mapPoint.pinStyle)
      )
      if isProgrammatic, let onSelectionProjection {
        onSelectionProjection(mapPoint, calloutAnchor)
      } else {
        onPointTap?(mapPoint, calloutAnchor)
      }
    }

    @objc func handleTap(_ sender: UITapGestureRecognizer) {
      guard sender.state == .ended else { return }
      let point = sender.location(in: mapView)
      let clusterRect = Self.hitTargetRect(around: point)
      logger.debug("handleTap at \(point.x, privacy: .public), \(point.y, privacy: .public)")

      // 1. Check cluster layers
      let clusterFeatures = mapView.visibleFeatures(
        in: clusterRect,
        styleLayerIdentifiers: [MapLayerID.clusterCircles]
      )
      if let cluster = clusterFeatures.first(where: { $0 is MLNPointFeatureCluster }) as? MLNPointFeatureCluster,
         let source = mapView.style?.source(withIdentifier: MapSourceID.points) as? MLNShapeSource {
        let zoom = source.zoomLevel(forExpanding: cluster)
        guard zoom >= 0 else { return }
        mapView.setCenter(cluster.coordinate, zoomLevel: zoom + 2.0, animated: true)
        return
      }

      // 2. Check point and name label layers (both clustered and fixed)
      let pointFeatures = mapView.visibleFeatures(
        at: point,
        styleLayerIdentifiers: [
          MapLayerID.unclusteredIcons, MapLayerID.fixedIcons,
          MapLayerID.nameLabels, MapLayerID.fixedNameLabels
        ]
      )
      logger.debug("pointFeatures: \(pointFeatures.count, privacy: .public), clusterFeatures: \(clusterFeatures.count, privacy: .public)")
      if let feature = pointFeatures.first,
         let idString = feature.attribute(forKey: "pointId") as? String,
         let id = UUID(uuidString: idString),
         let mapPoint = currentPoints.first(where: { $0.id == id }) {
        logger.debug("Matched pin: \(mapPoint.label ?? "unnamed", privacy: .public)")
        selectPoint(mapPoint)
        return
      }
      if let mapPoint = nearestExpandedTargetPoint(to: point) {
        selectPoint(mapPoint)
        return
      }

      // 3. Check badge text layers — dismiss any open callout but don't select
      let badgeFeatures = mapView.visibleFeatures(
        at: point,
        styleLayerIdentifiers: [MapLayerID.badgeText, MapLayerID.fixedBadgeText]
      )
      if badgeFeatures.first != nil {
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        onMapTap?(coordinate)
        return
      }

      // 4. Map background tap
      let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
      onMapTap?(coordinate)
    }

    @objc func handleLongPress(_ sender: UILongPressGestureRecognizer) {
      guard sender.state == .began else { return }
      let point = sender.location(in: mapView)
      let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
      onMapLongPress?(coordinate)
    }
  }
}

// MARK: - MLNMapView region helper

extension MLNMapView {
  var mlnRegion: MKCoordinateRegion {
    let bounds = visibleCoordinateBounds
    let center = CLLocationCoordinate2D(
      latitude: (bounds.sw.latitude + bounds.ne.latitude) / 2,
      longitude: (bounds.sw.longitude + bounds.ne.longitude) / 2
    )
    let span = MKCoordinateSpan(
      latitudeDelta: bounds.ne.latitude - bounds.sw.latitude,
      longitudeDelta: bounds.ne.longitude - bounds.sw.longitude
    )
    return MKCoordinateRegion(center: center, span: span)
  }
}
