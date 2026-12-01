import SwiftUI

/// The Live Map panel, shared by the bottom sheet and the docked column: the summary
/// and feed, or a packet's detail.
struct LiveMapPanelContent: View {
  static let horizontalPadding: CGFloat = 16

  let viewModel: LiveMapViewModel
  let labels: RxLogHopLabels
  let isConnected: Bool
  /// The sheet at medium or above, or the docked column: the feed is shown.
  let isExpanded: Bool
  /// False only at the collapsed detent when the packet row would not fit.
  let showsPacketRow: Bool
  let bottomPadding: CGFloat
  let onSeeAll: () -> Void
  /// Report the summary's fixed-height parts so the collapsed detent fits them.
  var onTopHeight: ((CGFloat) -> Void)?
  var onPacketRowHeight: ((CGFloat) -> Void)?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if viewModel.selectedPacketHash != nil {
          LiveMapPacketDetailView(
            arrivals: viewModel.selectedArrivals,
            routes: viewModel.selectedRoutes,
            labels: labels,
            onClose: { viewModel.selectedPacketHash = nil }
          )
        } else {
          LiveMapSummary(
            viewModel: viewModel,
            labels: labels,
            isConnected: isConnected,
            showsPacketRow: showsPacketRow,
            onSeeAll: isExpanded ? nil : onSeeAll,
            onTopHeight: onTopHeight,
            onPacketRowHeight: onPacketRowHeight
          )
          if isExpanded {
            feed
          }
        }
      }
      .padding(.horizontal, Self.horizontalPadding)
      .padding(.top, LiveMapCollapsedSummary.panelTopPadding)
      .padding(.bottom, bottomPadding)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private var feed: some View {
    LazyVStack(alignment: .leading, spacing: 12) {
      ForEach(viewModel.packets.dropFirst(viewModel.mode.isReplay ? 0 : 1)) { packet in
        Divider()
        LiveMapFeedRow(
          packet: packet,
          route: viewModel.route(for: packet.representative),
          labels: labels,
          onSelect: { viewModel.selectedPacketHash = packet.packetHash }
        )
      }
    }
  }
}
