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
  let toolboxAnchor: MapToolboxColumn.Anchor
  let onRecenter: () -> Void

  @AppStorage(AppStorageKey.mapStyleSelection.rawValue) private var mapStyleSelection: MapStyleSelection = .standard
  @AppStorage(AppStorageKey.mapShowGrid.rawValue) private var showsGrid = AppStorageKey.defaultMapShowGrid
  @AppStorage(AppStorageKey.mapNorthLocked.rawValue) private var isNorthLocked = AppStorageKey.defaultMapNorthLocked
  @State private var radioPinID = UUID()
  /// Read by the body so the map updates once its style loads and applies a held camera command.
  @State private var isStyleLoaded = false

  var body: some View {
    let hasActiveAnimations = !viewModel.scheduler.animations.isEmpty
    ZStack {
      MC1MapView(
        points: points,
        lines: trailLines,
        mapStyle: mapStyleSelection,
        isOffline: !appState.offlineMapService.isNetworkAvailable,
        showLabels: false,
        showsGrid: showsGrid,
        clusteringEnabled: false,
        showsUserLocation: false,
        isInteractive: true,
        showsScale: false,
        isNorthLocked: isNorthLocked,
        isPitchEnabled: false,
        cameraRegion: $viewModel.cameraRegion,
        cameraRegionVersion: viewModel.cameraRegionVersion,
        fitPadding: fitPadding,
        legalOrnamentBottomMargin: legalOrnamentBottomMargin,
        viewportHandoff: viewModel.viewportHandoff,
        onPointTap: { point, _ in selectRepeater(point) },
        onLineTap: { line in
          if let hash = Self.packetHash(fromTrailLineID: line.id) {
            viewModel.selectedPacketHash = hash
          }
        },
        onMapTap: { _ in viewModel.selectedPacketHash = nil },
        onCameraRegionChange: { viewModel.acceptUserCameraRegion($0) },
        geometryObserver: hasActiveAnimations
          ? .everyFrame { [projector] in projector.update(from: $0) }
          : .onSettle { [projector] in projector.update(from: $0) },
        isStyleLoaded: $isStyleLoaded
      )
      .ignoresSafeArea()

      if isStyleLoaded, hasActiveAnimations {
        LiveMapAnimationOverlay(viewModel: viewModel, projector: projector)
          .ignoresSafeArea()
      }

      MapToolboxPlacement(anchor: toolboxAnchor) {
        MapControlsToolbar(
          onLocationTap: onRecenter,
          isNorthLocked: $isNorthLocked,
          showsGrid: $showsGrid,
          mapStyleSelection: $mapStyleSelection,
          viewportBounds: { [viewModel] in viewModel.cameraRegion?.toMLNCoordinateBounds() }
        ) {
          filterMenu
          fitTrafficButton
        }
      }
    }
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
    if let radioLocation = viewModel.displayRadioLocation(for: radioLocation) {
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

  private static let lineIDSeparator: Character = "#"

  static func trailLineID(packetHash: String, trailIndex: Int, segmentIndex: Int) -> String {
    "\(packetHash)\(lineIDSeparator)\(trailIndex)\(lineIDSeparator)\(segmentIndex)"
  }

  static func packetHash(fromTrailLineID id: String) -> String? {
    guard let index = id.firstIndex(of: lineIDSeparator) else { return nil }
    return String(id[..<index])
  }

  /// Emits trails back-to-front (dimmed then highlighted, oldest to newest) so newer and highlighted
  /// routes paint on top and win top-most hit testing.
  static func trailLines(
    trails: [LiveMapAnimationScheduler.Trail],
    hiddenTypes: Set<PayloadType>,
    highlighted: Set<LiveMapAnimationScheduler.RouteSignature>,
    at now: Date,
    isDarkMode: Bool,
    highContrast: Bool
  ) -> [MapLine] {
    var dimmed: [MapLine] = []
    var emphasized: [MapLine] = []
    for (trailIndex, trail) in trails.enumerated().reversed() where !hiddenTypes.contains(trail.payloadType) {
      let ageOpacity = trail.opacity(at: now)
      guard trail.lastSeen <= now, ageOpacity > 0 else { continue }
      let signature = LiveMapAnimationScheduler.RouteSignature(trail.route)
      let isEmphasized = highlighted.isEmpty || highlighted.contains(signature)
      let opacity = ageOpacity * (isEmphasized ? trailOpacity : dimmedTrailOpacity)
      let color = trail.payloadType.liveMapUIColor(isDarkMode: isDarkMode, highContrast: highContrast)
      for (segmentIndex, segment) in trail.route.segments.enumerated() {
        let line = MapLine(
          id: trailLineID(packetHash: trail.packetHash, trailIndex: trailIndex, segmentIndex: segmentIndex),
          coordinates: [segment.from, segment.to],
          style: segment.isDashed ? .liveTrailDashed : .liveTrailSolid,
          opacity: opacity,
          color: color
        )
        if isEmphasized {
          emphasized.append(line)
        } else {
          dimmed.append(line)
        }
      }
    }
    return dimmed + emphasized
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
}
