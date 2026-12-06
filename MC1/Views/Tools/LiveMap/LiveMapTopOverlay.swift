import SwiftUI

struct LiveMapTopOverlay: View {
  @Environment(\.scenePhase) private var scenePhase

  @Bindable var viewModel: LiveMapViewModel
  @State private var topInset: CGFloat = 0

  private static let belowBarPadding: CGFloat = 8
  private static let pillSpacing: CGFloat = 8
  private static let horizontalPadding: CGFloat = 12
  private static let verticalPadding: CGFloat = 6

  var body: some View {
    placementView
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
  }

  @ViewBuilder
  private var placementView: some View {
    if #available(iOS 27.1, *) {
      VerticalBarAware { inTopBar in
        overlayContent(inTopBar: inTopBar)
      }
    } else {
      overlayContent(inTopBar: false)
    }
  }

  private func overlayContent(inTopBar: Bool) -> some View {
    ZStack(alignment: .top) {
      if inTopBar {
        if viewModel.mode.isReplay {
          replayTimeLabel
            .frame(height: topInset)
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(.container, edges: [.top, .horizontal])
        }
        outlierPill
          .padding(.top, Self.belowBarPadding)
      } else {
        VStack(spacing: Self.pillSpacing) {
          if viewModel.mode.isReplay {
            replayTimeLabel
          }
          outlierPill
        }
        .padding(.top, Self.belowBarPadding)
      }
    }
    .frame(maxWidth: .infinity, alignment: .top)
  }

  private var outlierPill: some View {
    MapOutlierExclusionPill(
      notice: viewModel.outlierNotice,
      onShowAll: { _ in viewModel.showAllFromOutlierNotice() },
      onDismiss: { viewModel.dismissOutlierNotice() }
    )
    .padding(.horizontal)
  }

  private var replayTimeLabel: some View {
    TimelineView(
      .animation(
        minimumInterval: LiveMapSummary.refreshInterval,
        paused: !viewModel.isReplayPlaying || scenePhase != .active
      )
    ) { _ in
      if let time = viewModel.replayTime(at: viewModel.now()) {
        Text(time, format: .dateTime.month(.abbreviated).day().hour().minute().second())
          .font(.subheadline.monospacedDigit().weight(.semibold))
          .padding(.horizontal, Self.horizontalPadding)
          .padding(.vertical, Self.verticalPadding)
          .liquidGlass(in: .capsule)
          .accessibilityLabel(L10n.Tools.Tools.LiveMap.Accessibility.replayTime(
            time.formatted(date: .abbreviated, time: .standard)
          ))
      }
    }
  }

  @available(iOS 27.1, *)
  private struct VerticalBarAware<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    @ViewBuilder var content: (_ inTopBar: Bool) -> Content

    var body: some View {
      content(toolbarVerticalEdge != nil)
    }
  }
}
