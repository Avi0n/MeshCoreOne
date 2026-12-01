import SwiftUI

/// The panel docked as a fixed-width column beside the map, as in Line of Sight.
struct LiveMapPairedLayout<Map: View, Panel: View>: View {
  let columnWidth: CGFloat
  let panelBackground: Color
  @ViewBuilder let map: Map
  @ViewBuilder let panel: Panel

  var body: some View {
    HStack(spacing: 0) {
      panel
        .frame(width: columnWidth)
        .frame(maxHeight: .infinity)
        .background(panelBackground)
      Divider()
      map
        .ignoresSafeArea(.container, edges: .top)
    }
  }
}
