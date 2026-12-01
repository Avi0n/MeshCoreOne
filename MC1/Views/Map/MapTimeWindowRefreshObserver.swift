import SwiftUI

/// Reads map-tab selection and scene phase outside `MapView` so tab switches do not
/// invalidate `MapCanvasView` while gating the rolling `lastHeard` refresh loop.
struct MapTimeWindowRefreshObserver: View {
  @Environment(\.appState) private var appState
  @Environment(\.scenePhase) private var scenePhase

  let lastHeard: MapLastHeardRange
  let viewModel: MapViewModel

  private var isVisible: Bool {
    appState.navigation.selectedTab == AppTab.map.rawValue && scenePhase == .active
  }

  private var refreshTaskID: MapLastHeardRange? {
    isVisible && lastHeard.isActive ? lastHeard : nil
  }

  var body: some View {
    Color.clear
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .task(id: refreshTaskID) {
        guard refreshTaskID != nil else { return }
        while !Task.isCancelled {
          try? await Task.sleep(for: MapView.timeWindowRefreshInterval)
          guard !Task.isCancelled else { return }
          viewModel.refreshTimeWindow()
        }
      }
      .onChange(of: isVisible) { _, visible in
        if visible {
          viewModel.refreshTimeWindow()
        }
      }
  }
}
