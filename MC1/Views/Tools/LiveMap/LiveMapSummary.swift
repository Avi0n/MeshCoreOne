import SwiftUI

/// The panel's header, timeline ruler, and one packet. Every part has a fixed height and the ruler
/// is never rebuilt, so the sheet stays put and a drag survives Live turning into Replay.
struct LiveMapSummary: View {
  /// Refresh cadence for the replay time and playhead while playing.
  static let refreshInterval: TimeInterval = 0.25
  /// How often the Live status recounts, so packets age out of its window with no new traffic.
  private static let statusRefreshInterval: TimeInterval = 10
  private static let liveDotSize: CGFloat = 8

  @Environment(\.scenePhase) private var scenePhase

  let viewModel: LiveMapViewModel
  let labels: RxLogHopLabels
  let isConnected: Bool
  /// False only at the collapsed detent when the packet would not fit.
  let showsPacketRow: Bool
  /// Nil once the feed is showing.
  let onSeeAll: (() -> Void)?
  /// Reports the header and timeline's height, which the collapsed detent always shows.
  var onTopHeight: ((CGFloat) -> Void)?
  var onPacketRowHeight: ((CGFloat) -> Void)?

  var body: some View {
    TimelineView(
      .animation(
        minimumInterval: Self.refreshInterval,
        paused: !viewModel.isReplayPlaying || scenePhase != .active
      )
    ) { _ in
      // The clock, not the schedule's date, so a resumed schedule cannot step the playhead back.
      let time = viewModel.replayTime(at: viewModel.now())
      VStack(alignment: .leading, spacing: LiveMapCollapsedSummary.rowSpacing) {
        VStack(alignment: .leading, spacing: LiveMapCollapsedSummary.rowSpacing) {
          header(time: time)
            .frame(minHeight: LiveMapTimeline.minimumHitHeight)
          LiveMapTimeline(viewModel: viewModel, playheadTime: time)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onTopHeight?($0) }
        if showsPacketRow {
          packetRow(time: time)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onPacketRowHeight?($0) }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: - Header

  @ViewBuilder
  private func header(time: Date?) -> some View {
    if let time {
      replayHeader(time: time)
    } else {
      liveHeader
    }
  }

  private var liveHeader: some View {
    HStack(alignment: .center) {
      titleBlock(title: L10n.Tools.Tools.LiveMap.live) {
        HStack(spacing: 6) {
          Circle()
            .fill(statusColor)
            .frame(width: Self.liveDotSize, height: Self.liveDotSize)
            .accessibilityHidden(true)
          TimelineView(
            .animation(
              minimumInterval: Self.statusRefreshInterval,
              paused: scenePhase != .active || !isConnected || viewModel.mode == .paused
            )
          ) { _ in
            Text(statusText(at: viewModel.now()))
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
      }
      Spacer()
      if let onSeeAll {
        Button(action: onSeeAll) {
          Text(L10n.Tools.Tools.LiveMap.seeAll)
            .font(.subheadline)
            .frame(minHeight: LiveMapTimeline.minimumHitHeight)
            .contentShape(.rect)
        }
      }
      Button {
        viewModel.togglePause()
      } label: {
        Label(
          viewModel.mode == .paused ? L10n.Tools.Tools.LiveMap.resume : L10n.Tools.Tools.LiveMap.pause,
          systemImage: viewModel.mode == .paused ? "play.fill" : "pause.fill"
        )
        .labelStyle(.iconOnly)
      }
      .liquidGlassSecondaryButtonStyle()
      .buttonBorderShape(.circle)
      .controlSize(.large)
      .disabled(!isConnected)
    }
  }

  private func replayHeader(time: Date) -> some View {
    HStack(alignment: .center) {
      titleBlock(title: L10n.Tools.Tools.LiveMap.replayTitle) {
        Text(time, format: .dateTime.month(.abbreviated).day().hour().minute().second())
          .font(.subheadline.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Spacer()
      speedMenu
      Button {
        viewModel.toggleReplayPlayback()
      } label: {
        Label(
          viewModel.isReplayPlaying ? L10n.Tools.Tools.LiveMap.pause : L10n.Tools.Tools.LiveMap.play,
          systemImage: viewModel.isReplayPlaying ? "pause.fill" : "play.fill"
        )
        .labelStyle(.iconOnly)
      }
      .liquidGlassSecondaryButtonStyle()
      .buttonBorderShape(.circle)
      .controlSize(.large)
      Button(L10n.Tools.Tools.LiveMap.live) {
        viewModel.returnToLive()
      }
      .liquidGlassProminentButtonStyle()
    }
  }

  private func titleBlock(title: String, @ViewBuilder subtitle: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
      subtitle()
    }
  }

  private var speedMenu: some View {
    Menu {
      Picker(L10n.Tools.Tools.LiveMap.Accessibility.speed, selection: Binding(
        get: { viewModel.replaySpeed },
        set: { viewModel.setReplaySpeed($0) }
      )) {
        ForEach(LiveMapReplaySpeed.allCases, id: \.self) { speed in
          Text(Self.speedLabel(speed)).tag(speed)
        }
      }
    } label: {
      Text(Self.speedLabel(viewModel.replaySpeed))
        .font(.subheadline.monospacedDigit().weight(.semibold))
        .frame(minWidth: LiveMapTimeline.minimumHitHeight, minHeight: LiveMapTimeline.minimumHitHeight)
        .contentShape(.rect)
    }
    .accessibilityLabel(L10n.Tools.Tools.LiveMap.Accessibility.speed)
    .accessibilityValue(Self.speedLabel(viewModel.replaySpeed))
  }

  private static func speedLabel(_ speed: LiveMapReplaySpeed) -> String {
    L10n.Tools.Tools.LiveMap.Replay.speed(Int(speed.rawValue))
  }

  // MARK: - Packet

  private func packetRow(time: Date?) -> some View {
    let packet = time == nil ? viewModel.latestPacket : viewModel.packetAtPlayhead(at: viewModel.now())
    return LiveMapFeedRow(
      packet: packet,
      route: packet.map { viewModel.route(for: $0.representative) } ?? .empty,
      labels: labels,
      reservesLines: true,
      onSelect: { viewModel.selectedPacketHash = packet?.packetHash }
    )
  }

  // MARK: - Status

  private var statusColor: Color {
    guard isConnected else { return .secondary }
    return viewModel.mode == .paused ? .orange : .green
  }

  private func statusText(at date: Date) -> String {
    guard isConnected else { return L10n.Tools.Tools.LiveMap.Status.notConnected }
    if viewModel.mode == .paused {
      return L10n.Tools.Tools.LiveMap.Status.paused(viewModel.pendingArrivals.count)
    }
    let count = viewModel.packetCount(within: LiveMapViewModel.statusWindow, at: date)
    return L10n.Tools.Tools.LiveMap.Status.listening(count)
  }
}
