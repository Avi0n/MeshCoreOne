import SwiftUI

/// The panel docked as a fixed-width column beside the map, as in Line of Sight.
struct LiveMapPairedLayout<Map: View, Panel: View, TopOverlay: View>: View {
  let columnWidth: CGFloat
  let panelBackground: Color
  @ViewBuilder let map: Map
  @ViewBuilder let panel: Panel
  @ViewBuilder let topOverlay: TopOverlay

  var body: some View {
    HStack(spacing: 0) {
      panel
        .frame(width: columnWidth)
        .frame(maxHeight: .infinity)
        .background(panelBackground)
      Divider()
      ZStack(alignment: .top) {
        map
          .ignoresSafeArea(.container, edges: .top)
        topOverlay
      }
    }
  }
}
