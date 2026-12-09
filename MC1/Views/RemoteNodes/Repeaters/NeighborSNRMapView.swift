import CoreLocation
import MapKit
import MapLibre
import MC1Services
import SwiftUI

/// Map of a repeater's neighbors: the repeater at center, each exact-match located neighbor pinned
/// with an SNR-colored link line. Neighbors that can't be placed are counted in a top pill that
/// pushes their list. The content is a pure function of data already in hand, so it carries plain
/// screen-lifetime parameters and holds only camera `@State` rather than a view model.
///
/// Pushed onto the host's navigation stack rather than presented modally: stacking a cover or
/// sheet on the telemetry sheet that hosts it collapses both presentations. The no-location list is
/// likewise a push, not a sheet, for the same reason.
struct NeighborSNRMapView: View {
  @Environment(\.appState) private var appState

  let session: RemoteNodeSessionDTO
  let neighbors: [NeighbourInfo]
  let contacts: [ContactDTO]
  let discoveredNodes: [DiscoveredNodeDTO]
  let userLocation: CLLocation?
  /// Hex width for unresolved identity prefixes. Captured with the neighbours fetch so map
  /// titles and no-location rows use the same value.
  let keyDisplayByteCount: Int

  @AppStorage(AppStorageKey.mapStyleSelection.rawValue) private var mapStyleSelection: MapStyleSelection = .standard
  @AppStorage(AppStorageKey.mapShowLabels.rawValue) private var showLabels = AppStorageKey.defaultMapShowLabels
  @AppStorage(AppStorageKey.mapShowGrid.rawValue) private var showsGrid = AppStorageKey.defaultMapShowGrid
  @AppStorage(AppStorageKey.mapClusteringEnabled.rawValue)
  private var clusteringEnabled = AppStorageKey.defaultMapClusteringEnabled
  @AppStorage(AppStorageKey.mapNorthLocked.rawValue) private var isNorthLocked = AppStorageKey.defaultMapNorthLocked
  @AppStorage(AppStorageKey.mapFilterNeighborSNR.rawValue)
  private var mapFilterRaw: String = ""

  @State private var cameraRegion: MKCoordinateRegion?

  private var mapFilter: MapFilterState {
    MapFilterPreferences.state(fromRaw: mapFilterRaw, host: .neighborSNR)
  }

  private var mapFilterBinding: Binding<MapFilterState> {
    MapFilterPreferences.binding(raw: $mapFilterRaw, host: .neighborSNR)
  }

  @State private var cameraRegionVersion = 0
  @State private var isCenteredOnUser = false
  @State private var plotted: NeighborSNRMapBuilder.PlottedNeighbors?
  @State private var showingNoLocationList = false
  @State private var isStyleLoaded = false
  @State private var outlierNotice: MapOutlierNotice?
  @State private var hasEmittedInitialNotice = false

  private static let topOverlaySpacing: CGFloat = 8

  var body: some View {
    ZStack(alignment: .bottom) {
      MC1MapView(
        points: plotted?.points ?? [],
        lines: plotted?.lines ?? [],
        mapStyle: mapStyleSelection,
        isOffline: !appState.offlineMapService.isNetworkAvailable,
        showLabels: showLabels,
        showsGrid: showsGrid,
        clusteringEnabled: clusteringEnabled,
        showsUserLocation: true,
        isInteractive: true,
        showsScale: true,
        isNorthLocked: isNorthLocked,
        cameraRegion: $cameraRegion,
        cameraRegionVersion: cameraRegionVersion,
        onPointTap: nil,
        onMapTap: nil,
        onCameraRegionChange: {
          cameraRegion = $0
          outlierNotice = nil
        },
        isStyleLoaded: $isStyleLoaded,
        isCenteredOnUser: $isCenteredOnUser
      )
      .ignoresSafeArea()

      toolbarOverlay
    }
    .overlay(alignment: .top) {
      VStack(spacing: Self.topOverlaySpacing) {
        if let unplottable = plotted?.unplottable, !unplottable.isEmpty {
          noLocationPill(count: unplottable.count)
        }
        MapOutlierExclusionPill(
          notice: outlierNotice,
          onShowAll: { showAllFromOutlierNotice($0) },
          onDismiss: { outlierNotice = nil }
        )
        .padding(.horizontal)
      }
      .safeAreaPadding(.top)
    }
    .navigationTitle(L10n.RemoteNodes.RemoteNodes.Status.neighborsMapTitle)
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(isPresented: $showingNoLocationList) {
      if let unplottable = plotted?.unplottable {
        NeighborsNoLocationList(
          unplottable: unplottable,
          keyDisplayByteCount: keyDisplayByteCount
        )
      }
    }
    .onAppear {
      MapFilterPreferences.ensureMigrated(raw: &mapFilterRaw, host: .neighborSNR)
      guard plotted == nil else { return }
      let built = rebuildPlotted()
      withAnimation { plotted = built }
      setCameraRegion(built.region)
    }
    // The map gates camera moves until its style finishes loading, which usually lands after
    // the on-appear fit. Re-issue the fit on that signal so the nodes frame deterministically
    // rather than depending on an incidental re-render.
    .onChange(of: isStyleLoaded) { _, loaded in
      guard loaded, let cameraRegion else { return }
      setCameraRegion(cameraRegion)
      emitInitialOutlierNoticeIfNeeded()
    }
    .onChange(of: mapFilterRaw) { _, _ in
      outlierNotice = nil
      plotted = rebuildPlotted()
    }
    .mapOutlierNoticeAutoDismiss(notice: outlierNotice) {
      outlierNotice = nil
    }
    .onDisappear {
      outlierNotice = nil
    }
  }

  private func rebuildPlotted() -> NeighborSNRMapBuilder.PlottedNeighbors {
    NeighborSNRMapBuilder.build(
      session: session,
      neighbors: neighbors,
      contacts: contacts,
      discoveredNodes: discoveredNodes,
      userLocation: userLocation,
      filter: mapFilter,
      keyDisplayByteCount: keyDisplayByteCount
    )
  }

  /// Glanceable count of neighbors that couldn't be placed; tapping pushes their list. Styled like
  /// the trace path map's top banner so the two maps read the same.
  private func noLocationPill(count: Int) -> some View {
    Button {
      showingNoLocationList = true
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "mappin.slash")
        Text(L10n.RemoteNodes.RemoteNodes.Status.neighborsNotShown(count))
      }
      .font(.subheadline.weight(.medium))
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .liquidGlass(in: .capsule)
    }
    .buttonStyle(.plain)
    .transition(.move(edge: .top).combined(with: .opacity))
  }

  private var toolbarOverlay: some View {
    MapToolboxPlacement {
      MapControlsToolbar(
        onLocationTap: centerOnMyLocation,
        isCenteredOnUser: isCenteredOnUser,
        isNorthLocked: $isNorthLocked,
        showLabels: $showLabels,
        clusteringEnabled: $clusteringEnabled,
        showsGrid: $showsGrid,
        mapStyleSelection: $mapStyleSelection,
        viewportBounds: { cameraRegion?.toMLNCoordinateBounds() },
        filter: MapFilterControl(host: .neighborSNR, state: mapFilterBinding)
      ) {
        centerAllButton
      }
    }
  }

  /// Centers and fits the camera in one step: `MC1MapView` ignores a region whose version
  /// still matches the last applied one, so the region and the version bump must move together.
  private func setCameraRegion(_ region: MKCoordinateRegion?) {
    guard let region else { return }
    cameraRegion = region
    cameraRegionVersion += 1
  }

  private func centerOnMyLocation() {
    outlierNotice = nil
    isCenteredOnUser = appState.centerOnUserLocation { setCameraRegion($0) }
  }

  /// Re-fits the camera to the repeater and its plotted neighbors. Disabled when nothing is plottable.
  private var centerAllButton: some View {
    Button(L10n.Map.Map.Controls.centerAll, systemImage: "arrow.up.left.and.arrow.down.right") {
      isCenteredOnUser = false
      setCameraRegion(plotted?.region)
      emitOutlierNotice(from: plotted?.fit)
    }
    .mapControlButton(tint: plotted?.region == nil ? .secondary : .primary)
    .disabled(plotted?.region == nil)
  }

  private func emitInitialOutlierNoticeIfNeeded() {
    guard !hasEmittedInitialNotice else { return }
    hasEmittedInitialNotice = true
    emitOutlierNotice(from: plotted?.fit)
  }

  private func emitOutlierNotice(from fit: MapCameraFit.Result?) {
    guard let fit, fit.hasExcludedOutliers else {
      outlierNotice = nil
      return
    }
    outlierNotice = MapOutlierNotice(excludedCount: fit.excludedCount, fullRegion: fit.fullRegion)
  }

  private func showAllFromOutlierNotice(_ region: MKCoordinateRegion) {
    outlierNotice = nil
    setCameraRegion(region)
  }
}

// MARK: - No Location List

/// Pushed list of neighbors that could not be placed reliably (ambiguous, unlocated, or
/// unresolved). Reuses `NeighborRow`, including its "?" fallback-match affordance.
private struct NeighborsNoLocationList: View {
  let unplottable: [NeighborSNRMapBuilder.UnplottableNeighbor]
  let keyDisplayByteCount: Int

  var body: some View {
    List(unplottable, id: \.neighbor.publicKeyPrefix) { item in
      NeighborRow(
        neighbor: item.neighbor,
        displayName: item.displayName,
        matchKind: item.matchKind,
        keyDisplayByteCount: keyDisplayByteCount
      )
    }
    .navigationTitle(L10n.RemoteNodes.RemoteNodes.Status.neighborsNotShown(unplottable.count))
    .navigationBarTitleDisplayMode(.inline)
  }
}
