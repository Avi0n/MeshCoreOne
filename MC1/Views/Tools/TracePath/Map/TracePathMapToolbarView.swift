import MapKit
import MapLibre
import MC1Services
import SwiftUI

/// Map controls toolbar for trace path map view (location, filter, labels, style)
struct TracePathMapToolbarView: View {
  @Environment(\.appState) private var appState
  @Bindable var mapViewModel: TracePathMapViewModel
  @Binding var mapStyleSelection: MapStyleSelection
  @Binding var showLabels: Bool
  @Binding var showsGrid: Bool
  @Binding var clusteringEnabled: Bool
  @Binding var isNorthLocked: Bool
  @Binding var isCenteredOnUser: Bool
  var filter: MapFilterControl

  var body: some View {
    MapToolboxPlacement {
      MapControlsToolbar(
        onLocationTap: {
          isCenteredOnUser = appState.centerOnUserLocation { mapViewModel.setCameraRegion($0) }
        },
        isCenteredOnUser: isCenteredOnUser,
        isNorthLocked: $isNorthLocked,
        showLabels: $showLabels,
        clusteringEnabled: $clusteringEnabled,
        showsGrid: $showsGrid,
        mapStyleSelection: $mapStyleSelection,
        viewportBounds: { [mapViewModel] in mapViewModel.cameraRegion?.toMLNCoordinateBounds() },
        filter: filter
      ) {
        if mapViewModel.hasPath {
          Button(L10n.Contacts.Contacts.Trace.Map.centerOnPath, systemImage: "arrow.up.left.and.arrow.down.right") {
            isCenteredOnUser = false
            mapViewModel.centerOnPath()
          }
          .mapControlButton(tint: .primary)
        } else {
          let isEmpty = !mapViewModel.hasRepeatersForCenterAll
          Button(L10n.Map.Map.Controls.centerAllRepeaters, systemImage: "arrow.up.left.and.arrow.down.right") {
            isCenteredOnUser = false
            mapViewModel.centerOnAllRepeaters()
          }
          .mapControlButton(tint: isEmpty ? .secondary : .primary)
          .disabled(isEmpty)
        }
      }
    }
  }
}
