import CoreLocation
import MapKit
import MC1Services
import SwiftUI

/// The full-bleed map: the radio dot, the animation overlay, the control capsule, and the replay time label.
struct LiveMapMapCanvas: View {
  /// Half the 44 pt target: a tap this close to a projected route selects it.
  static let routeHitRadius: CGFloat = 22

  @Environment(\.appState) private var appState

  @Bindable var viewModel: LiveMapViewModel
  let projector: LiveMapProjector
  let radioLocation: CLLocationCoordinate2D?
  let cameraEdgePadding: UIEdgeInsets
  let cameraContentInset: UIEdgeInsets?
  let cameraBottomSheetFraction: CGFloat?
  let mapOverlayBottomPadding: CGFloat
  let onRecenter: () -> Void

  @AppStorage(AppStorageKey.mapStyleSelection.rawValue) private var mapStyleSelection: MapStyleSelection = .standard
  @AppStorage(AppStorageKey.mapShowLabels.rawValue) private var showLabels = AppStorageKey.defaultMapShowLabels
  @AppStorage(AppStorageKey.mapNorthLocked.rawValue) private var isNorthLocked = AppStorageKey.defaultMapNorthLocked
  @State private var radioPinID = UUID()
  @State private var rendererID = UUID()
  /// Read by the body so the map updates once its style loads and applies a held camera command.
  @State private var isStyleLoaded = false
  @State private var topInset: CGFloat = 0

  var body: some View {
    ZStack {
      MC1MapView(
        points: points,
        lines: [],
        mapStyle: mapStyleSelection,
        isOffline: !appState.offlineMapService.isNetworkAvailable,
        showLabels: showLabels,
        clusteringEnabled: false,
        showsUserLocation: false,
        isInteractive: true,
        showsScale: false,
        isNorthLocked: isNorthLocked,
        cameraRegion: $viewModel.cameraRegion,
        cameraRegionVersion: viewModel.cameraRegionVersion,
        cameraEdgePadding: cameraEdgePadding,
        cameraBottomSheetFraction: cameraBottomSheetFraction,
        cameraContentInset: cameraContentInset,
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

      if isStyleLoaded {
        LiveMapAnimationOverlay(viewModel: viewModel, projector: projector)
          .ignoresSafeArea()
      }

      if viewModel.mode.isReplay {
        ReplayTimePlacement(topInset: topInset) {
          replayTimeLabel
        }
      }

      // Lifted above a sheet, the toolbox would collide with the vertical bar's own buttons,
      // so it stays beside the bar instead.
      MapToolboxPlacement(
        bottomPadding: mapOverlayBottomPadding,
        followsVerticalBar: mapOverlayBottomPadding == 0,
        hugsVerticalBar: true
      ) {
        MapControlsToolbar(
          onLocationTap: onRecenter,
          isNorthLocked: $isNorthLocked,
          showLabels: $showLabels,
          mapStyleSelection: $mapStyleSelection,
          viewportBounds: viewModel.cameraRegion?.toMLNCoordinateBounds()
        ) {
          fitTrafficButton
          filterMenu
        }
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
    .onAppear { viewModel.mountMapRenderer(rendererID) }
    .onDisappear { viewModel.unmountMapRenderer(rendererID) }
  }

  /// Known repeaters as dots, then this radio's dot on top; routes show as streaks, not pins.
  private var points: [MapPoint] {
    let selectedID = viewModel.selectedRepeaterID
    var points = viewModel.repeaterPins.pins.map { pin in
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
    if let radioLocation {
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

  private func selectRepeater(_ point: MapPoint) {
    guard viewModel.repeaterPins.selection(id: point.id) != nil else { return }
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
      ForEach(LiveMapPacketStyle.allCases, id: \.self) { style in
        Toggle(isOn: shownBinding(for: style)) {
          Label(style.name, systemImage: style.systemImage)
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

  private func shownBinding(for style: LiveMapPacketStyle) -> Binding<Bool> {
    Binding(
      get: { !style.payloadTypes.contains(where: viewModel.isHidden) },
      set: { isShown in
        for type in style.payloadTypes {
          viewModel.setHidden(!isShown, for: type)
        }
      }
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
        if distance <= Self.routeHitRadius, distance < (best?.distance ?? .infinity) {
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
