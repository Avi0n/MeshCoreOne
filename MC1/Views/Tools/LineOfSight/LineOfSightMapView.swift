import CoreLocation
import MapKit
import MC1Services
import SwiftUI

/// Map canvas for one Line of Sight workspace. Camera ownership stays on the
/// view model so a layout change can restore the retained region.
struct LineOfSightMapView: View {
  @Bindable var viewModel: LineOfSightViewModel
  @Environment(\.appState) private var appState

  var mapOverlayBottomPadding: CGFloat
  var fitBottomPadding: CGFloat
  var onRepeaterTap: (ContactDTO) -> Void
  var onMapTap: (CLLocationCoordinate2D) -> Void
  var onMapLongPress: (CLLocationCoordinate2D) -> Void

  @AppStorage(AppStorageKey.mapStyleSelection.rawValue) private var mapStyleSelection: MapStyleSelection = .standard
  @AppStorage(AppStorageKey.mapShowLabels.rawValue) private var showLabels = AppStorageKey.defaultMapShowLabels
  @AppStorage(AppStorageKey.mapShowGrid.rawValue) private var showsGrid = AppStorageKey.defaultMapShowGrid
  @AppStorage(AppStorageKey.mapClusteringEnabled.rawValue)
  private var clusteringEnabled = AppStorageKey.defaultMapClusteringEnabled
  @AppStorage(AppStorageKey.mapNorthLocked.rawValue) private var isNorthLocked = AppStorageKey.defaultMapNorthLocked

  @State private var isCenteredOnUser = false

  var body: some View {
    ZStack {
      MC1MapView(
        points: viewModel.mapPoints,
        lines: viewModel.mapLines,
        mapStyle: mapStyleSelection,
        isOffline: !appState.offlineMapService.isNetworkAvailable,
        showLabels: showLabels,
        showsGrid: showsGrid,
        clusteringEnabled: clusteringEnabled,
        showsUserLocation: true,
        isInteractive: true,
        showsScale: true,
        isNorthLocked: isNorthLocked,
        cameraRegion: $viewModel.cameraRegion,
        cameraRegionVersion: viewModel.cameraRegionVersion,
        fitPadding: UIEdgeInsets(top: 0, left: 0, bottom: fitBottomPadding, right: 0),
        viewportHandoff: viewModel.viewportHandoff,
        onPointTap: { point, _ in
          if let repeater = viewModel.repeatersWithLocation.first(where: { $0.id == point.id }) {
            onRepeaterTap(repeater)
          }
        },
        onMapTap: onMapTap,
        onMapLongPress: onMapLongPress,
        onCameraRegionChange: { region in
          viewModel.acceptUserCameraRegion(region)
        },
        isCenteredOnUser: $isCenteredOnUser
      )
      .ignoresSafeArea()

      MapToolboxPlacement(anchor: .bottom(padding: mapOverlayBottomPadding)) {
        mapControls
      }
    }
    .onAppear {
      viewModel.showLabels = showLabels
    }
    .onChange(of: showLabels) { _, newValue in
      viewModel.showLabels = newValue
    }
  }

  private var mapControls: some View {
    MapControlsToolbar(
      onLocationTap: {
        Task {
          if let location = try? await appState.locationService.requestCurrentLocation() {
            viewModel.setCameraRegion(MKCoordinateRegion(
              center: location.coordinate,
              span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
            ))
            isCenteredOnUser = true
          }
        }
      },
      isCenteredOnUser: isCenteredOnUser,
      isNorthLocked: $isNorthLocked,
      showLabels: $showLabels,
      clusteringEnabled: $clusteringEnabled,
      showsGrid: $showsGrid,
      mapStyleSelection: $mapStyleSelection,
      viewportBounds: { [viewModel] in viewModel.cameraRegion?.toMLNCoordinateBounds() }
    ) {
      let isEmpty = viewModel.repeatersWithLocation.isEmpty
      Button(L10n.Map.Map.Controls.centerAllRepeaters, systemImage: "arrow.up.left.and.arrow.down.right") {
        isCenteredOnUser = false
        viewModel.centerOnAllRepeaters()
      }
      .mapControlButton(tint: isEmpty ? .secondary : .primary)
      .disabled(isEmpty)
    }
  }
}
