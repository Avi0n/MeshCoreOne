import MapKit
import MapLibre
import MC1Services
import OSLog
import SwiftUI

private let logger = Logger(subsystem: "com.mc1", category: "MapPins")

struct MC1MapView: UIViewRepresentable {
  @Environment(\.mapColorSchemePreference) private var mapColorSchemePreference
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @AppStorage(AppStorageKey.mapShowGrid.rawValue) private var storedShowsGrid = AppStorageKey.defaultMapShowGrid

  // Data
  let points: [MapPoint]
  let lines: [MapLine]
  let mapStyle: MapStyleSelection
  var isOffline: Bool = false

  private var basemapIsDark: Bool {
    resolvedMapIsDark(preference: mapColorSchemePreference, colorScheme: colorScheme)
  }

  enum GeometryObserver {
    case onSettle((MLNMapView) -> Void)
    case everyFrame((MLNMapView) -> Void)

    var reportsEveryFrame: Bool {
      if case .everyFrame = self { true } else { false }
    }

    func notify(_ mapView: MLNMapView) {
      switch self {
      case let .onSettle(handler), let .everyFrame(handler):
        handler(mapView)
      }
    }
  }

  // Configuration
  let showLabels: Bool
  var clusteringEnabled: Bool = true
  let showsUserLocation: Bool
  let isInteractive: Bool
  let showsScale: Bool
  var isNorthLocked: Bool = false
  var isPitchEnabled: Bool = true

  // Camera
  @Binding var cameraRegion: MKCoordinateRegion?
  let cameraRegionVersion: Int
  var fitPadding: UIEdgeInsets = .zero
  /// When set, the MapLibre logo and attribution sit this far above the safe-area bottom so overlay chrome does not cover them.
  var legalOrnamentBottomMargin: CGFloat?

  // A point ID and version reproject programmatic selection after camera changes.
  // Retained callers can update the anchor without changing logical selection.
  var selectionRequestID: UUID?
  var selectionRequestVersion: Int = 0

  var viewportHandoff: MapViewportHandoff?

  // Output callbacks
  let onPointTap: ((MapPoint, CGPoint) -> Void)?
  var onSelectionProjection: ((MapPoint, CGPoint) -> Void)?
  var onLineTap: ((MapLine) -> Void)?
  let onMapTap: ((CLLocationCoordinate2D) -> Void)?
  var onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
  let onCameraRegionChange: ((MKCoordinateRegion) -> Void)?
  var geometryObserver: GeometryObserver?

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

    if isInteractive {
      mapView.isPitchEnabled = isPitchEnabled
    } else {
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
    context.coordinator.attach(viewportHandoff: viewportHandoff)

    return mapView
  }

  static func dismantleUIView(_ mapView: MLNMapView, coordinator: Coordinator) {
    coordinator.captureViewport()
    coordinator.attach(viewportHandoff: nil)
    coordinator.isDismantled = true
    coordinator.pendingRegionTask?.cancel()
    coordinator.tearDownIdleFrameRate()
    mapView.delegate = nil
  }

  func updateUIView(_ mapView: MLNMapView, context: Context) {
    let coordinator = context.coordinator
    coordinator.isUpdatingFromSwiftUI = true
    defer { coordinator.isUpdatingFromSwiftUI = false }

    // Refresh callbacks
    coordinator.onPointTap = onPointTap
    coordinator.onSelectionProjection = onSelectionProjection
    coordinator.onLineTap = onLineTap
    coordinator.onMapTap = onMapTap
    coordinator.onMapLongPress = onMapLongPress
    coordinator.onCameraRegionChange = onCameraRegionChange
    coordinator.geometryObserver = geometryObserver
    coordinator.attach(viewportHandoff: viewportHandoff)
    coordinator.currentNorthLocked = isNorthLocked
    coordinator.setIsStyleLoaded = { isStyleLoaded.wrappedValue = $0 }
    coordinator.setIsCenteredOnUser = { isCenteredOnUser.wrappedValue = $0 }
    coordinator.currentPoints = points
    coordinator.currentLines = lines
    coordinator.currentShowsGrid = storedShowsGrid
    coordinator.currentIsHighContrast = colorSchemeContrast == .increased
    // Set before the styleURL below: a theme switch changes the styleURL and triggers
    // a reload, so didFinishLoading -> renderAll must already see the new theme.
    coordinator.currentIsDarkMode = basemapIsDark
    coordinator.currentIsOffline = isOffline
    coordinator.currentShowLabels = showLabels
    coordinator.currentClusteringEnabled = clusteringEnabled
    coordinator.pendingCameraCommand = cameraRegion.map {
      Coordinator.CameraCommand(
        region: $0,
        version: cameraRegionVersion,
        fitPadding: fitPadding,
        isInteractive: isInteractive
      )
    }

    // Style URL change — compare against our tracked value, not mapView.styleURL
    // which MapLibre may transiently nil during layout/rotation.
    let newStyleURL = mapStyle.styleURL(isDarkMode: basemapIsDark, isOffline: isOffline)
    if coordinator.lastAppliedStyleURL != newStyleURL {
      coordinator.lastAppliedStyleURL = newStyleURL
      coordinator.isStyleLoaded = false
      coordinator.wakeFrameRate()
      mapView.styleURL = newStyleURL
    }
    coordinator.currentMapStyle = mapStyle

    // User location
    if mapView.showsUserLocation != showsUserLocation {
      mapView.showsUserLocation = showsUserLocation
    }

    // North lock and pitch
    if isInteractive {
      mapView.isRotateEnabled = !isNorthLocked
      if isNorthLocked, mapView.direction != 0 {
        coordinator.wakeFrameRate()
        mapView.setDirection(0, animated: true)
      }
      if mapView.isPitchEnabled != isPitchEnabled {
        mapView.isPitchEnabled = isPitchEnabled
      }
    }

    coordinator.syncStyleLayersIfReady(in: mapView)

    Self.applyOrnamentMargins(to: mapView, bottomClearance: legalOrnamentBottomMargin)

    // Camera region (version-number pattern)
    coordinator.restoreViewportIfNeeded()
    updateCameraRegion(in: mapView, coordinator: coordinator)
    if coordinator.isStyleLoaded, !coordinator.isDismantled, !coordinator.isUserInteracting, coordinator.currentShowsGrid {
      coordinator.refreshGridShape(mapView: mapView)
    }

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
    coordinator.pendingCameraCommand = cameraRegion.map {
      Coordinator.CameraCommand(
        region: $0,
        version: cameraRegionVersion,
        fitPadding: fitPadding,
        isInteractive: isInteractive
      )
    }
    coordinator.applyCameraRegionIfNeeded()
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
    let idleMapView = IdleAwareMapView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    let scrollWheelZoomGesture = UIPanGestureRecognizer()
    let rendererID = UUID()
    let idleClock: any Clock<Duration>

    var mapView: MLNMapView {
      idleMapView
    }

    init(idleClock: (any Clock<Duration>)? = nil) {
      self.idleClock = idleClock ?? ContinuousClock()
      super.init()
      configureScrollWheelZoom()
      configureIdleFrameRate()
    }

    // Callbacks
    var onPointTap: ((MapPoint, CGPoint) -> Void)?
    var onSelectionProjection: ((MapPoint, CGPoint) -> Void)?
    var onLineTap: ((MapLine) -> Void)?
    var onMapTap: ((CLLocationCoordinate2D) -> Void)?
    var onMapLongPress: ((CLLocationCoordinate2D) -> Void)?
    var onCameraRegionChange: ((MKCoordinateRegion) -> Void)?
    var geometryObserver: GeometryObserver?
    var viewportHandoff: MapViewportHandoff?
    var setIsStyleLoaded: ((Bool) -> Void)?
    var setIsCenteredOnUser: ((Bool) -> Void)?

    struct CameraCommand {
      let region: MKCoordinateRegion
      let version: Int
      let fitPadding: UIEdgeInsets
      let isInteractive: Bool
    }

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
    var pendingCameraCommand: CameraCommand?
    var pendingRegionTask: Task<Void, Never>?
    var idleFrameRateTask: Task<Void, Never>?
    var idleActivityGeneration: UInt64 = 0
    var idleTaskToken: UInt64 = 0
    var currentShowLabels = true
    var lastAppliedShowLabels: Bool?
    var currentClusteringEnabled = true
    var lastAppliedClusteringEnabled: Bool?
    /// The basemap theme in force, mirrored from the view so `renderAll` can pick the
    /// location-dot recency palette at style-load time. Kept current by `updateUIView`.
    var currentIsDarkMode = false
    var currentIsOffline = false
    var currentShowsGrid = false
    var lastAppliedShowsGrid: Bool?
    var currentIsHighContrast = false
    var lastAppliedGridPaletteKey: GridPaletteKey?
    var gridPad: MaidenheadGrid?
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

    func mapView(_ mapView: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
      guard annotation is MLNUserLocation else { return nil }
      return StaticUserLocationAnnotationView(frame: .zero)
    }

    func mapViewWillStartLoadingMap(_ mapView: MLNMapView) {
      wakeFrameRate()
    }

    func mapViewWillStartRenderingMap(_ mapView: MLNMapView) {
      wakeFrameRate()
    }

    func mapViewWillStartRenderingFrame(_ mapView: MLNMapView) {
      wakeFrameRate()
    }

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
      wakeFrameRate()
      MapLabelLocalizer.localize(
        style.layers,
        languageCode: Bundle.main.preferredLocalizations.first ?? MapLabelLocalizer.defaultLanguageCode
      )
      isStyleLoaded = true

      // Clear stale source/layer tracking refs from the previous style.
      clusterSource = nil
      fixedSource = nil
      lastAppliedPoints = []
      lastAppliedClusterablePoints = []
      lastAppliedFixedPoints = []
      lastAppliedLines = []
      lastAppliedMapStyle = nil
      lastAppliedClusteringEnabled = nil
      lastAppliedShowLabels = nil
      gridPad = nil
      lastAppliedShowsGrid = nil
      lastAppliedGridPaletteKey = nil

      PinSpriteRenderer.renderAll(into: style, isDarkMode: currentIsDarkMode)
      style.performsPlacementTransitions = false
      setupRasterSources(style: style, mapView: mapView)
      setupLineLayers(style: style)

      updatePointSource(mapView: mapView)
      updateLineSource(mapView: mapView)
      lastAppliedMapStyle = currentMapStyle
      lastAppliedPoints = currentPoints
      lastAppliedClusteringEnabled = currentClusteringEnabled
      lastAppliedShowLabels = currentShowLabels
      lastAppliedLines = currentLines

      restoreViewportIfNeeded()
      applyCameraRegionIfNeeded()
      applyGridSwitch(mapView: mapView)
      setIsStyleLoaded?(true)
      reportMapGeometry()
    }

    func syncStyleLayersIfReady(in mapView: MLNMapView) {
      guard !isDismantled,
            isStyleLoaded,
            !isUserInteracting,
            mapView.style != nil else { return }

      if let currentMapStyle, lastAppliedMapStyle != currentMapStyle {
        wakeFrameRate()
        updateRasterLayerVisibility(mapView: mapView)
        lastAppliedMapStyle = currentMapStyle
      }
      if lastAppliedPoints != currentPoints
        || lastAppliedClusteringEnabled != currentClusteringEnabled {
        wakeFrameRate()
        updatePointSource(mapView: mapView)
        lastAppliedPoints = currentPoints
        lastAppliedClusteringEnabled = currentClusteringEnabled
      }
      if lastAppliedLines != currentLines {
        wakeFrameRate()
        updateLineSource(mapView: mapView)
        lastAppliedLines = currentLines
      }
      if lastAppliedShowLabels != currentShowLabels {
        wakeFrameRate()
        updateLabelVisibility(mapView: mapView, showLabels: currentShowLabels)
        lastAppliedShowLabels = currentShowLabels
      }
      if lastAppliedShowsGrid != currentShowsGrid {
        wakeFrameRate()
        applyGridSwitch(mapView: mapView)
      } else if currentShowsGrid, lastAppliedGridPaletteKey != currentGridPaletteKey, let style = mapView.style {
        wakeFrameRate()
        applyGridPaint(style: style)
      }
    }

    func applyCameraRegionIfNeeded() {
      if viewportHandoff != nil, !isStyleLoaded { return }
      guard let command = pendingCameraCommand,
            command.version != lastAppliedRegionVersion else { return }

      let region = command.region
      guard CLLocationCoordinate2DIsValid(region.center) else {
        lastAppliedRegionVersion = command.version
        return
      }

      // Corners are center ± span/2, so a non-finite span makes MapLibre's LatLng
      // constructor throw and abort the process — and the latitude clamp below can't
      // catch it because Swift's max/min propagate NaN. Skip the update when non-finite.
      guard region.span.latitudeDelta.isFinite,
            region.span.longitudeDelta.isFinite else {
        lastAppliedRegionVersion = command.version
        return
      }

      let isInflated = mapView.window.map { mapView.bounds.height > $0.bounds.height * 1.5 } ?? false
      let canAnimate = viewportHandoff == nil || hasAppliedCameraCommandInRenderer
      let animated = lastAppliedRegionVersion > 0 && canAnimate && !isInflated
      lastAppliedRegionVersion = command.version

      // Clamp latitude so a near-pole center can't push a corner past ±90 (another
      // LatLng abort). Longitude is left unclamped because MapLibre wraps it.
      let limit = MC1MapView.latitudeLimit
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
      var padding = command.fitPadding
      if command.isInteractive {
        let insets = mapView.safeAreaInsets
        padding.top = max(padding.top, insets.top + 20)
        padding.left = max(padding.left, insets.left + 20)
      }

      wakeFrameRate()
      if let windowSize = mapView.window?.bounds.size,
         mapView.bounds.height > windowSize.height * 1.5 {
        let centerLat = min(limit, max(-limit, (bounds.sw.latitude + bounds.ne.latitude) / 2))
        let centerLon = (bounds.sw.longitude + bounds.ne.longitude) / 2
        let latSpanMeters = abs(bounds.ne.latitude - bounds.sw.latitude) * 111_000
        let lonSpanMeters = abs(bounds.ne.longitude - bounds.sw.longitude) * 111_000
          * cos(centerLat * .pi / 180)

        let usableWidth = max(1, Double(windowSize.width) - Double(padding.left + padding.right))
        let usableHeight = max(1, Double(windowSize.height) - Double(padding.top + padding.bottom))

        let mppForLat = latSpanMeters / usableHeight
        let mppForLon = lonSpanMeters / usableWidth
        let requiredMPP = max(mppForLat, mppForLon)

        let currentMPP = mapView.metersPerPoint(atLatitude: centerLat)
        if requiredMPP > 0, currentMPP > 0 {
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
      } else {
        mapView.setVisibleCoordinateBounds(
          bounds,
          edgePadding: padding,
          animated: animated,
          completionHandler: nil
        )
      }
      didApplyCameraCommand()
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
      wakeFrameRate()
      guard let geometryObserver, geometryObserver.reportsEveryFrame else { return }
      reportMapGeometry()
    }

    private func reportMapGeometry() {
      guard !isDismantled, let geometryObserver else { return }
      if isUpdatingFromSwiftUI {
        DispatchQueue.main.async { [weak self] in
          self?.reportMapGeometry()
        }
      } else {
        geometryObserver.notify(mapView)
      }
    }

    func attach(viewportHandoff newHandoff: MapViewportHandoff?) {
      guard viewportHandoff !== newHandoff else { return }
      viewportHandoff?.unmount(rendererID)
      viewportHandoff = newHandoff
      newHandoff?.mount(rendererID)
    }

    func restoreViewportIfNeeded() {
      guard !isDismantled, isStyleLoaded, !hasInitializedViewport,
            let viewport = viewportHandoff?.viewport else { return }
      wakeFrameRate()
      viewport.apply(to: mapView, northLocked: currentNorthLocked)
      lastAppliedRegionVersion = viewport.appliedCameraCommandVersion
      hasInitializedViewport = true
      captureViewport()
    }

    func didApplyCameraCommand() {
      guard viewportHandoff != nil else { return }
      hasAppliedCameraCommandInRenderer = true
      hasInitializedViewport = true
      captureViewport()
    }

    func captureViewport() {
      guard !isDismantled, hasInitializedViewport, let viewportHandoff else { return }
      viewportHandoff.markReady(renderer: rendererID)
      viewportHandoff.capture(
        MapViewportSnapshot(mapView: mapView, appliedCameraCommandVersion: lastAppliedRegionVersion),
        renderer: rendererID
      )
    }

    private static let userGestureReasons: MLNCameraChangeReason = [
      .gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut,
      .gestureRotate, .gestureTilt, .gestureOneFingerZoom
    ]

    func mapViewRegionIsChanging(_ mapView: MLNMapView) {
      isUserInteracting = true
      wakeFrameRate()
    }

    func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      wakeFrameRate()
      // A user drag/zoom/rotate moves the camera off the user's location, so clear the
      // centered-on-user flag. Programmatic recenters keep it — the location button sets
      // it back to true when it centers the map.
      guard !reason.isDisjoint(with: Self.userGestureReasons) else { return }
      let report = setIsCenteredOnUser
      DispatchQueue.main.async { report?(false) }
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
      isUserInteracting = false
      syncStyleLayersIfReady(in: mapView)
      if currentShowsGrid {
        refreshGridShape(mapView: mapView)
      }
      wakeFrameRate()
      reportMapGeometry()
      let isUserGesture = !reason.isDisjoint(with: Self.userGestureReasons)
      if isUserGesture {
        userCameraDidChange()
      } else {
        captureViewport()
      }
    }

    func userCameraDidChange() {
      if viewportHandoff != nil, isStyleLoaded {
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
        wakeFrameRate()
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

      if let onLineTap, let line = tappedLine(at: point) {
        onLineTap(line)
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
