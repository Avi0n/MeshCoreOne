import CoreLocation
import MapKit
import MC1Services
import SwiftUI

/// The full-bleed map: the radio dot, trail lines, active animation overlay, the control capsule,
/// and the replay time label.
struct LiveMapMapCanvas: View {
  private static let trailOpacity: Double = 0.35
  private static let dimmedTrailOpacity: Double = 0.1

  @Environment(\.appState) private var appState
  @Environment(\.mapColorSchemePreference) private var mapColorSchemePreference
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  @Bindable var viewModel: LiveMapViewModel
  let projector: LiveMapProjector
  let radioLocation: CLLocationCoordinate2D?
  let fitPadding: UIEdgeInsets
  let legalOrnamentBottomMargin: CGFloat?
  let mapOverlayBottomPadding: CGFloat
  let onRecenter: () -> Void

  @AppStorage(AppStorageKey.mapStyleSelection.rawValue) private var mapStyleSelection: MapStyleSelection = .standard
  @AppStorage(AppStorageKey.mapNorthLocked.rawValue) private var isNorthLocked = AppStorageKey.defaultMapNorthLocked
  @State private var radioPinID = UUID()
  @State private var rendererID = UUID()
  /// Read by the body so the map updates once its style loads and applies a held camera command.
  @State private var isStyleLoaded = false
  @State private var topInset: CGFloat = 0

  var body: some View {
    let hasActiveAnimations = !viewModel.scheduler.animations.isEmpty
    ZStack {
      MC1MapView(
        points: points,
        lines: trailLines,
        mapStyle: mapStyleSelection,
        isOffline: !appState.offlineMapService.isNetworkAvailable,
        showLabels: false,
        clusteringEnabled: false,
        showsUserLocation: false,
        isInteractive: true,
        showsScale: false,
        isNorthLocked: isNorthLocked,
        isPitchEnabled: false,
        reportsGeometryEveryFrame: hasActiveAnimations,
        cameraRegion: $viewModel.cameraRegion,
        cameraRegionVersion: viewModel.cameraRegionVersion,
        fitPadding: fitPadding,
        legalOrnamentBottomMargin: legalOrnamentBottomMargin,
        viewportSnapshotProvider: { viewModel.viewport },
        onViewportReady: { viewModel.viewportReady(renderer: rendererID) },
        onViewportCapture: { viewModel.captureViewport($0, renderer: rendererID) },
        onPointTap: { point, _ in selectRepeater(point) },
        onMapTap: selectRoute(near:),
        onCameraRegionChange: { viewModel.acceptUserCameraRegion($0) },
        onMapGeometryChange: { [projector] in projector.update(from: $0) },
        isStyleLoaded: $isStyleLoaded
      )
      .ignoresSafeArea()

      if isStyleLoaded, hasActiveAnimations {
        LiveMapAnimationOverlay(viewModel: viewModel, projector: projector)
          .ignoresSafeArea()
      }

      if viewModel.mode.isReplay {
        ReplayTimePlacement(topInset: topInset) {
          replayTimeLabel
        }
      }

      MapToolboxPlacement(anchor: .bottom(padding: mapOverlayBottomPadding)) {
        MapControlsToolbar(
          onLocationTap: onRecenter,
          isNorthLocked: $isNorthLocked,
          mapStyleSelection: $mapStyleSelection,
          viewportBoundsProvider: { [viewModel] in viewModel.cameraRegion?.toMLNCoordinateBounds() }
        ) {
          filterMenu
          fitTrafficButton
        }
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
    .onAppear { viewModel.mountMapRenderer(rendererID) }
    .onDisappear { viewModel.unmountMapRenderer(rendererID) }
  }

  /// Known repeaters as dots, then this radio's dot on top.
  private var points: [MapPoint] {
    let selectedID = viewModel.selectedRepeaterID
    var points = viewModel.nodeIndex.repeaterPins.map { pin in
      MapPoint(
        id: pin.selection.id,
        coordinate: pin.coordinate,
        pinStyle: pin.selection.id == selectedID ? .repeaterDotSelected : .repeaterDot,
        label: nil,
        isClusterable: false,
        hopIndex: nil,
        badgeText: nil
      )
    }
    if let radioLocation = viewModel.displayRadioLocation ?? radioLocation {
      points.append(MapPoint(
        id: radioPinID,
        coordinate: radioLocation,
        pinStyle: .radioDot,
        label: nil,
        isClusterable: false,
        hopIndex: nil,
        badgeText: nil
      ))
    }
    return points
  }

  private var trailLines: [MapLine] {
    let highlighted = Set(viewModel.selectedRoutes.map(LiveMapAnimationScheduler.RouteSignature.init))
    let isDarkMode = resolvedMapIsDark(preference: mapColorSchemePreference, colorScheme: colorScheme)
    return Self.trailLines(
      trails: viewModel.scheduler.trails(at: viewModel.trailDisplayDate),
      hiddenTypes: viewModel.hiddenPayloadTypes,
      highlighted: highlighted,
      at: viewModel.trailDisplayDate,
      isDarkMode: isDarkMode,
      highContrast: colorSchemeContrast == .increased
    )
  }

  static func trailLines(
    trails: [LiveMapAnimationScheduler.Trail],
    hiddenTypes: Set<PayloadType>,
    highlighted: Set<LiveMapAnimationScheduler.RouteSignature>,
    at now: Date,
    isDarkMode: Bool,
    highContrast: Bool
  ) -> [MapLine] {
    var lines: [MapLine] = []
    for (trailIndex, trail) in trails.enumerated() where !hiddenTypes.contains(trail.payloadType) {
      let ageOpacity = trail.opacity(at: now)
      guard trail.lastSeen <= now, ageOpacity > 0 else { continue }
      let signature = LiveMapAnimationScheduler.RouteSignature(trail.route)
      let emphasisOpacity = highlighted.isEmpty || highlighted.contains(signature)
        ? trailOpacity
        : dimmedTrailOpacity
      let opacity = ageOpacity * emphasisOpacity
      let cssColor = trail.payloadType.liveMapCSSColor(isDarkMode: isDarkMode, highContrast: highContrast)
      for (segmentIndex, segment) in trail.route.segments.enumerated() {
        lines.append(MapLine(
          id: "\(trailIndex)-\(segmentIndex)-\(trail.packetHash)",
          coordinates: [segment.from, segment.to],
          style: segment.isDashed ? .liveTrailDashed : .liveTrailSolid,
          opacity: opacity,
          color: cssColor
        ))
      }
    }
    return lines
  }

  private func selectRepeater(_ point: MapPoint) {
    guard viewModel.nodeIndex.repeaterSelection(id: point.id) != nil else { return }
    viewModel.selectedRepeaterID = point.id
  }

  private var fitTrafficButton: some View {
    let isEmpty = viewModel.timeline.isEmpty
    return Button(L10n.Tools.Tools.LiveMap.Accessibility.showAllNodes, systemImage: "arrow.up.left.and.arrow.down.right") {
      viewModel.frameTraffic()
    }
    .mapControlButton(tint: isEmpty ? .secondary : .primary)
    .disabled(isEmpty)
  }

  private var filterMenu: some View {
    let isFiltering = !viewModel.hiddenPayloadTypes.isEmpty
    return Menu {
      ForEach(PayloadType.liveMapFilterOrder, id: \.self) { type in
        Toggle(isOn: shownBinding(for: type)) {
          Label(type.liveMapName, systemImage: type.liveMapSystemImage)
        }
      }
    } label: {
      Label(
        L10n.Tools.Tools.LiveMap.Accessibility.filter,
        systemImage: isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      )
    }
    .menuActionDismissBehavior(.disabled)
    .mapControlButton(tint: .primary)
    .accessibilityLabel(L10n.Tools.Tools.LiveMap.Accessibility.filter)
  }

  private func shownBinding(for type: PayloadType) -> Binding<Bool> {
    Binding(
      get: { !viewModel.isHidden(type) },
      set: { viewModel.setHidden(!$0, for: type) }
    )
  }

  private var replayTimeLabel: some View {
    TimelineView(.periodic(from: .now, by: LiveMapSummary.refreshInterval)) { timeline in
      if let time = viewModel.replayTime(at: timeline.date) {
        Text(time, format: .dateTime.month(.abbreviated).day().hour().minute().second())
          .font(.subheadline.monospacedDigit().weight(.semibold))
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .liquidGlass(in: .capsule)
          .accessibilityLabel(L10n.Tools.Tools.LiveMap.Accessibility.replayTime(
            time.formatted(date: .abbreviated, time: .standard)
          ))
      }
    }
  }

  /// Selects the packet whose trail passes nearest the tap, within the 44 pt target.
  private func selectRoute(near coordinate: CLLocationCoordinate2D) {
    guard let tap = projector.point(for: coordinate) else { return }
    var best: (hash: String, distance: CGFloat)?
    for trail in viewModel.scheduler.trails(at: Date()) where !viewModel.isHidden(trail.payloadType) {
      for segment in trail.route.segments {
        guard let from = projector.point(for: segment.from), let to = projector.point(for: segment.to) else { continue }
        let distance = Self.distance(from: tap, toSegment: from, to)
        if distance <= MC1MapView.Coordinator.hitTargetRadius, distance < (best?.distance ?? .infinity) {
          best = (trail.packetHash, distance)
        }
      }
    }
    if let best {
      viewModel.selectedPacketHash = best.hash
    }
  }

  static func distance(from point: CGPoint, toSegment start: CGPoint, _ end: CGPoint) -> CGFloat {
    let dx = end.x - start.x
    let dy = end.y - start.y
    let lengthSquared = dx * dx + dy * dy
    guard lengthSquared > 0 else { return hypot(point.x - start.x, point.y - start.y) }
    let t = max(0, min(1, ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared))
    return hypot(point.x - (start.x + t * dx), point.y - (start.y + t * dy))
  }
}

/// Centers the replay time on the full width. Beside a vertical bar the title sits at the leading
/// edge, so the time rises into the top bar; elsewhere it sits just below the centered title.
private struct ReplayTimePlacement<Label: View>: View {
  private static var belowBarPadding: CGFloat {
    8
  }

  let topInset: CGFloat
  @ViewBuilder var label: () -> Label

  var body: some View {
    if #available(iOS 27.1, *) {
      VerticalBarAware(topInset: topInset, label: label)
    } else {
      placed(inTopBar: false)
    }
  }

  fileprivate func placed(inTopBar: Bool) -> some View {
    VStack(spacing: 0) {
      if inTopBar {
        label()
          .frame(height: topInset)
      } else {
        label()
          .padding(.top, Self.belowBarPadding)
      }
      Spacer()
    }
    .frame(maxWidth: .infinity)
    .ignoresSafeArea(.container, edges: inTopBar ? [.top, .horizontal] : .horizontal)
  }

  @available(iOS 27.1, *)
  private struct VerticalBarAware: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    let topInset: CGFloat
    @ViewBuilder var label: () -> Label

    var body: some View {
      ReplayTimePlacement(topInset: topInset, label: label)
        .placed(inTopBar: toolbarVerticalEdge != nil)
    }
  }
}
