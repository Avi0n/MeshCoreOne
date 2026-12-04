import MC1Services
import SwiftUI

/// Shows the last saved readings and refreshes Watchlist nodes on demand.
struct WatchlistView: View {
  @Environment(\.appState) private var appState
  @State private var hasAppearedOnce = false
  @State private var reloadTick = 0

  let radioID: UUID
  let selfPublicKey: Data?
  let contacts: [ContactDTO]
  let pendingRemovalIDs: Set<UUID>
  let coordinator: WatchlistRefreshCoordinator
  let onSelect: (ContactDTO) -> Void
  let onLogIn: (ContactDTO) -> Void

  private var sections: WatchlistDirectory.Sections {
    WatchlistDirectory.sections(
      in: contacts,
      radioID: radioID,
      selfPublicKey: selfPublicKey,
      pendingRemovalIDs: pendingRemovalIDs
    )
  }

  var body: some View {
    let sections = sections
    let rows = sections.allRows

    Group {
      if sections.isEmpty {
        ContentUnavailableView {
          Label(L10n.Contacts.Contacts.Watchlist.empty, systemImage: "server.rack")
        } description: {
          Text(L10n.Contacts.Contacts.Watchlist.emptyDescription)
        }
      } else {
        List {
          WatchlistProgressSection(coordinator: coordinator)
          if !sections.repeaters.isEmpty {
            WatchlistSectionView(
              title: L10n.Contacts.Contacts.Segment.repeaters,
              rows: sections.repeaters,
              coordinator: coordinator,
              isReady: appState.connectionState == .ready,
              onSelect: onSelect,
              onLogIn: onLogIn
            )
          }
          if !sections.companions.isEmpty {
            WatchlistSectionView(
              title: L10n.Contacts.Contacts.Segment.contacts,
              rows: sections.companions,
              coordinator: coordinator,
              isReady: appState.connectionState == .ready,
              onSelect: onSelect,
              onLogIn: onLogIn
            )
          }
        }
      }
    }
    .task(id: LoadReadingsKey(radioID: radioID, rowIDs: rows.map(\.id), reloadTick: reloadTick)) {
      await coordinator.loadReadings(for: rows, radioID: radioID)
    }
    .onAppear {
      if hasAppearedOnce {
        reloadTick &+= 1
      } else {
        hasAppearedOnce = true
      }
    }
    .modifier(WatchlistAnnouncementModifier(coordinator: coordinator))
    .navigationTitle(L10n.Contacts.Contacts.List.watchlist)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        WatchlistToolbarRefreshControl(
          coordinator: coordinator,
          rows: rows,
          isReady: appState.connectionState == .ready
        )
      }
    }
  }
}

private struct LoadReadingsKey: Equatable {
  let radioID: UUID
  let rowIDs: [UUID]
  let reloadTick: Int
}

private struct WatchlistAnnouncementModifier: ViewModifier {
  let coordinator: WatchlistRefreshCoordinator

  func body(content: Content) -> some View {
    content.onChange(of: coordinator.activePhase) { _, newPhase in
      guard newPhase == .retryingViaFlood else { return }
      AccessibilityNotification.Announcement(L10n.Contacts.Contacts.Watchlist.phaseRetryingViaFlood).post()
    }
  }
}

private struct WatchlistProgressSection: View {
  let coordinator: WatchlistRefreshCoordinator

  var body: some View {
    if let progress = coordinator.progress {
      Section {} header: {
        VStack(alignment: .leading, spacing: WatchlistRowLayout.progressSpacing) {
          Text(L10n.Contacts.Contacts.Watchlist.progress(min(progress.completed + 1, progress.total), progress.total))
          ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
        }
      }
    }
  }
}

private struct WatchlistToolbarRefreshControl: View {
  let coordinator: WatchlistRefreshCoordinator
  let rows: [ContactDTO]
  let isReady: Bool

  private var progressText: String? {
    coordinator.progress.map {
      L10n.Contacts.Contacts.Watchlist.progress(min($0.completed + 1, $0.total), $0.total)
    }
  }

  private var failedRowCount: Int {
    rows.count { coordinator.failures[$0.id] != nil }
  }

  private var activeRowCount: Int {
    rows.count - failedRowCount
  }

  var body: some View {
    if coordinator.isRefreshing {
      Button {
        coordinator.cancelRefresh()
      } label: {
        Label(L10n.Localizable.Common.cancel, systemImage: "xmark")
      }
      .accessibilityValue(progressText ?? "")
    } else if failedRowCount > 0, activeRowCount > 0 {
      Menu {
        Button {
          coordinator.refresh(rows, scope: .skippingFailed)
        } label: {
          Label(L10n.Contacts.Contacts.Watchlist.refreshActive(activeRowCount), systemImage: "arrow.clockwise")
        }
        Button {
          coordinator.refresh(rows, scope: .failedOnly)
        } label: {
          Label(L10n.Contacts.Contacts.Watchlist.retryFailed(failedRowCount), systemImage: "arrow.counterclockwise")
        }
        Divider()
        Button {
          coordinator.refresh(rows, scope: .all)
        } label: {
          Label(L10n.Contacts.Contacts.Watchlist.refreshAll(rows.count), systemImage: "arrow.clockwise")
        }
      } label: {
        Label(L10n.Contacts.Contacts.Watchlist.refresh, systemImage: "arrow.clockwise")
      }
      .disabled(!isReady)
    } else {
      Button {
        coordinator.refresh(rows, scope: .all)
      } label: {
        Label(L10n.Contacts.Contacts.Watchlist.refresh, systemImage: "arrow.clockwise")
      }
      .disabled(!isReady || rows.isEmpty)
    }
  }
}

private struct WatchlistSectionView: View {
  let title: String
  let rows: [ContactDTO]
  let coordinator: WatchlistRefreshCoordinator
  let isReady: Bool
  let onSelect: (ContactDTO) -> Void
  let onLogIn: (ContactDTO) -> Void

  var body: some View {
    Section(title) {
      ForEach(rows) { contact in
        WatchlistRowItem(
          contact: contact,
          coordinator: coordinator,
          isReady: isReady,
          onSelect: onSelect,
          onLogIn: onLogIn
        )
      }
    }
  }
}

private struct WatchlistRowItem: View {
  let contact: ContactDTO
  let coordinator: WatchlistRefreshCoordinator
  let isReady: Bool
  let onSelect: (ContactDTO) -> Void
  let onLogIn: (ContactDTO) -> Void

  private var isActive: Bool {
    coordinator.activeContactID == contact.id
  }

  private var canStartRefresh: Bool {
    isReady && !coordinator.isRefreshing
  }

  private var footerKind: WatchlistStatusFooter.Kind? {
    if let failure = coordinator.failures[contact.id] {
      return .failure(failure)
    }
    if let warning = coordinator.partialWarnings[contact.id] {
      return .partial(warning)
    }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WatchlistRowLayout.footerSpacing) {
      Button {
        onSelect(contact)
      } label: {
        WatchlistRow(
          contact: contact,
          reading: coordinator.batteryReadings[contact.id],
          isActive: isActive,
          activePhase: isActive ? coordinator.activePhase : nil,
          phaseDeadline: isActive ? coordinator.phaseDeadline : nil
        )
      }
      .buttonStyle(.plain)
      if !isActive, let footerKind {
        WatchlistStatusFooter(
          kind: footerKind,
          allowsLogin: contact.type == .repeater,
          isActionDisabled: !isReady || coordinator.isRefreshing,
          onLogIn: { onLogIn(contact) }
        )
      }
    }
    .contextMenu {
      Button {
        coordinator.refresh([contact])
      } label: {
        Label(L10n.Contacts.Contacts.Watchlist.refresh, systemImage: "arrow.clockwise")
      }
      .disabled(!canStartRefresh)
    }
    .swipeActions(edge: .leading, allowsFullSwipe: true) {
      if canStartRefresh {
        Button {
          coordinator.refresh([contact])
        } label: {
          Label(L10n.Contacts.Contacts.Watchlist.refresh, systemImage: "arrow.clockwise")
        }
        .tint(.accentColor)
      }
    }
  }
}

private enum WatchlistRowLayout {
  static let rowSpacing: CGFloat = 4
  static let titleSpacing: CGFloat = 8
  static let inlineSpacing: CGFloat = 6
  static let progressSpacing: CGFloat = 6
  static let footerSpacing: CGFloat = 8
}

private struct WatchlistStatusFooter: View {
  enum Kind: Equatable {
    case failure(WatchlistRefreshCoordinator.FailureRecord)
    case partial(WatchlistRefreshCoordinator.PartialWarning)
  }

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.scenePhase) private var scenePhase
  let kind: Kind
  let allowsLogin: Bool
  let isActionDisabled: Bool
  let onLogIn: () -> Void

  private var showsLogInButton: Bool {
    guard allowsLogin else { return false }
    if case let .failure(failure) = kind {
      return failure.kind == .noReply
    }
    return false
  }

  private func labelText(at date: Date) -> String {
    switch kind {
    case let .failure(failure):
      WatchlistReading.failureText(failure, now: date)
    case let .partial(warning):
      WatchlistReading.partialWarningText(warning, now: date)
    }
  }

  private var statusLabel: some View {
    TimelineView(ForegroundMinuteSchedule(isPaused: scenePhase == .background)) { context in
      Label(
        labelText(at: context.date),
        systemImage: "exclamationmark.triangle.fill"
      )
      .labelStyle(.titleAndIcon)
      .font(.footnote)
      .foregroundStyle(.orange)
    }
  }

  private var logInButton: some View {
    Button(L10n.Contacts.Contacts.Watchlist.logInAndRetry, action: onLogIn)
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(.small)
      .disabled(isActionDisabled)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WatchlistRowLayout.footerSpacing) {
      Divider()
      if showsLogInButton {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: WatchlistRowLayout.inlineSpacing) {
            statusLabel
            logInButton
          }
        } else {
          HStack(spacing: WatchlistRowLayout.titleSpacing) {
            statusLabel
            Spacer(minLength: 0)
            logInButton
          }
        }
      } else {
        statusLabel
      }
    }
  }
}

private struct CountdownSchedule: TimelineSchedule {
  let deadline: Date
  let isPaused: Bool

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
    guard !isPaused else { return [startDate] }
    let remaining = Int(ceil(deadline.timeIntervalSince(startDate)))
    guard remaining > 0 else { return [startDate] }
    return (0...remaining).map { startDate.addingTimeInterval(TimeInterval($0)) }
  }
}

private struct WatchlistRow: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let contact: ContactDTO
  let reading: WatchlistRefreshCoordinator.BatteryReading?
  let isActive: Bool
  let activePhase: WatchlistRefreshCoordinator.RefreshPhase?
  let phaseDeadline: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: WatchlistRowLayout.rowSpacing) {
      HStack(alignment: .firstTextBaseline, spacing: WatchlistRowLayout.titleSpacing) {
        Text(contact.displayName)
          .font(.headline)
          .foregroundStyle(.primary)
        Spacer(minLength: 0)
        battery
      }
      TimelineView(ForegroundMinuteSchedule(isPaused: scenePhase == .background)) { context in
        VStack(alignment: .leading, spacing: WatchlistRowLayout.rowSpacing) {
          Text(WatchlistReading.detailLine(contact, now: context.date))
            .font(.subheadline)
          HStack(spacing: WatchlistRowLayout.inlineSpacing) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
              .font(.caption)
              .accessibilityHidden(true)
            Text(WatchlistReading.pathText(contact))
              .font(.caption.monospaced())
              .lineLimit(nil)
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(WatchlistReading.pathAccessibilityLabel(contact))
          if !isActive {
            Text(WatchlistReading.checkedLine(reading, now: context.date))
              .font(.footnote)
          }
        }
        .foregroundStyle(.secondary)
      }
      if isActive {
        HStack(spacing: WatchlistRowLayout.inlineSpacing) {
          ProgressView()
            .controlSize(.mini)
          Text(WatchlistReading.phaseText(activePhase ?? .checkingStatus))
            .font(.footnote)
            .foregroundStyle(activePhase == .retryingViaFlood ? .orange : .secondary)
          Spacer(minLength: 0)
          if let phaseDeadline {
            TimelineView(CountdownSchedule(deadline: phaseDeadline, isPaused: scenePhase == .background)) { context in
              if let remaining = WatchlistReading.remainingSeconds(until: phaseDeadline, at: context.date) {
                Text(WatchlistReading.countdownText(seconds: remaining))
                  .font(.footnote.monospacedDigit())
                  .foregroundStyle(.secondary)
                  .contentTransition(.numericText(countsDown: true))
                  .accessibilityLabel(L10n.RemoteNodes.RemoteNodes.Auth.secondsRemaining(remaining))
              }
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
    .animation(reduceMotion ? nil : .default, value: activePhase)
  }

  @ViewBuilder
  private var battery: some View {
    if let batteryText = WatchlistReading.battery(reading, contact: contact) {
      Text(batteryText)
        .font(.subheadline.monospacedDigit())
        .foregroundStyle(isActive ? .secondary : .primary)
    }
  }
}
