import Foundation
import MC1Services
import MeshCore
import os
import OSLog

/// Manages device battery polling, threshold checks, and low-battery notifications.
@Observable
@MainActor
final class BatteryMonitor {
  private struct BackgroundFetchGate: Sendable {
    var nextAllowedDate: Date = .distantPast
    var isFetching = false
  }

  private let logger = Logger(subsystem: "com.mc1", category: "BatteryMonitor")
  private let defaults: UserDefaults
  private weak var connectionManager: ConnectionManager?
  private nonisolated let backgroundFetchGate = OSAllocatedUnfairLock(initialState: BackgroundFetchGate())
  private var alertTracker = LowBatteryAlertTracker()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func configure(connectionManager: ConnectionManager) {
    self.connectionManager = connectionManager
  }

  private func context(for services: ServiceContainer) -> ConnectionCallbackContext? {
    guard let connectionManager, let snapshot = connectionManager.currentConnection,
          snapshot.services === services, connectionManager.isCurrent(snapshot) else { return nil }
    return ConnectionCallbackContext(snapshot)
  }

  private func isCurrent(_ context: ConnectionCallbackContext) -> Bool {
    guard let connectionManager else { return false }
    return !Task.isCancelled && context.isCurrent(connectionManager)
  }

  /// Current device battery info (nil if not fetched or disconnected)
  var deviceBattery: BatteryInfo?

  /// Task for initial battery fetch on connect (cancelled on disconnect)
  private var bootstrapTask: Task<Void, Never>?

  /// Task for periodic battery refresh (cancelled on disconnect/background)
  private var batteryRefreshTask: Task<Void, Never>?

  /// Deduplicates overlapping battery fetches across foreground loop, RX wake, and BGTask.
  private var inFlightFetchTask: Task<Void, Never>?

  /// Tracks last successful battery fetch for background piggybacking
  private var lastSuccessfulFetchDate: Date?

  /// Called when battery info is updated, for Live Activity
  var onBatteryChanged: ((_ battery: BatteryInfo) -> Void)?

  var shouldRunRefreshLoopProvider: (@MainActor () -> Bool)?

  #if DEBUG
    var isRefreshLoopActiveForTesting: Bool {
      batteryRefreshTask != nil
    }

    func waitForBootstrapForTesting() async {
      await bootstrapTask?.value
    }
  #endif

  private static let refreshIntervalSeconds: TimeInterval = 120
  private static let refreshToleranceSeconds: TimeInterval = 5
  static let backgroundBatteryInterval: TimeInterval = 900
  static let backgroundFailureBackoffSeconds: TimeInterval = 120

  /// The active OCV array for the connected device
  func activeBatteryOCVArray(for device: DeviceDTO?) -> [Int] {
    device?.activeOCVArray ?? OCVPreset.liIon.ocvArray
  }

  // MARK: - Public API

  /// Fetch device battery level on demand
  func fetchDeviceBattery(services: ServiceContainer?, device: DeviceDTO?) async {
    guard let services else {
      if let existingTask = inFlightFetchTask {
        await existingTask.value
      }
      backgroundFetchGate.withLock { $0.isFetching = false }
      return
    }
    await runBatteryFetch(services: services, device: device, clearBatteryOnFailure: true)
  }

  /// Fetches battery only when both the background interval and failure backoff have elapsed.
  func fetchBatteryIfOverdue(services: ServiceContainer?, device: DeviceDTO?, now: Date = .now) async {
    if let last = lastSuccessfulFetchDate,
       now.timeIntervalSince(last) < Self.backgroundBatteryInterval { return }
    let canProceed = backgroundFetchGate.withLock { state in
      guard !state.isFetching, now >= state.nextAllowedDate else { return false }
      state.isFetching = true
      return true
    }
    guard canProceed else { return }
    await fetchDeviceBattery(services: services, device: device)
  }

  /// Checks overdue and backoff state off the main actor so high-rate RX wakes
  /// never hop to `@MainActor` or stall the RX stream.
  nonisolated func requestOverdueBackgroundFetch(
    now: Date = .now,
    perform: @escaping @MainActor @Sendable () async -> Void
  ) {
    let shouldStart = backgroundFetchGate.withLock { state -> Bool in
      guard !state.isFetching, now >= state.nextAllowedDate else { return false }
      state.isFetching = true
      return true
    }
    guard shouldStart else { return }
    Task(priority: .utility) { @MainActor [weak self] in
      await perform()
      self?.backgroundFetchGate.withLock { $0.isFetching = false }
    }
  }

  private func applyFetchedBattery(_ battery: BatteryInfo, device: DeviceDTO?) {
    let ocv = activeBatteryOCVArray(for: device)
    let previousPercent = deviceBattery?.percentage(using: ocv)
    let newPercent = battery.percentage(using: ocv)
    if deviceBattery != battery {
      deviceBattery = battery
    }
    let now = Date.now
    lastSuccessfulFetchDate = now
    let nextAllowed = now.addingTimeInterval(Self.backgroundBatteryInterval)
    backgroundFetchGate.withLock { $0.nextAllowedDate = nextAllowed }
    if previousPercent != newPercent {
      onBatteryChanged?(battery)
    }
  }

  /// Start battery monitoring for a newly connected device.
  /// Defers bootstrap so connection setup is not blocked by device request timeouts.
  func start(services: ServiceContainer, device: DeviceDTO?) {
    guard let context = context(for: services) else { return }
    stop()
    bootstrapTask = Task { @MainActor [weak self] in
      guard let self else { return }

      do {
        let battery = try await services.settingsService.getBattery()
        guard isCurrent(context) else { return }
        applyFetchedBattery(battery, device: device)
      } catch {
        guard isCurrent(context) else { return }
        logger.debug("Deferred battery bootstrap failed: \(error.localizedDescription, privacy: .public)")
        let nextAllowed = Date.now.addingTimeInterval(Self.backgroundFailureBackoffSeconds)
        backgroundFetchGate.withLock { $0.nextAllowedDate = nextAllowed }
        if deviceBattery != nil {
          deviceBattery = nil
        }
      }

      guard isCurrent(context) else { return }
      await evaluateBatteryThresholds(device: device, services: services)
      guard isCurrent(context) else { return }
      startRefreshLoop(services: services, device: device)
    }
  }

  /// Stop battery monitoring (disconnect or background)
  func stop() {
    bootstrapTask?.cancel()
    bootstrapTask = nil
    batteryRefreshTask?.cancel()
    batteryRefreshTask = nil
    inFlightFetchTask?.cancel()
    inFlightFetchTask = nil
    backgroundFetchGate.withLock { $0.isFetching = false }
  }

  /// Drops the fetched reading. Already-sent alerts stay recorded for this radio.
  func clearFetchedBattery() {
    deviceBattery = nil
    lastSuccessfulFetchDate = nil
    backgroundFetchGate.withLock {
      $0.nextAllowedDate = .distantPast
      $0.isFetching = false
    }
  }

  /// Check for battery thresholds crossed while app was backgrounded.
  /// Posts a single notification if any thresholds were missed.
  func checkMissedBatteryThreshold(device: DeviceDTO?, services: ServiceContainer?) async {
    guard let device, let services, context(for: services) != nil else { return }
    await runBatteryFetch(services: services, device: device, clearBatteryOnFailure: false)
  }

  /// Restart the battery refresh loop (e.g., returning to foreground)
  func startRefreshLoop(services: ServiceContainer, device: DeviceDTO?) {
    batteryRefreshTask?.cancel()
    batteryRefreshTask = nil
    guard shouldRunRefreshLoopProvider?() ?? true else { return }
    guard let context = context(for: services) else { return }
    batteryRefreshTask = Task { [weak self] in
      while true {
        do {
          try await Task.sleep(
            for: .seconds(Self.refreshIntervalSeconds),
            tolerance: .seconds(Self.refreshToleranceSeconds)
          )
        } catch {
          break
        }
        guard let self, isCurrent(context) else { break }
        await fetchDeviceBattery(services: services, device: device)
      }
    }
  }

  private func runBatteryFetch(
    services: ServiceContainer,
    device: DeviceDTO?,
    clearBatteryOnFailure: Bool
  ) async {
    if let existingTask = inFlightFetchTask {
      await existingTask.value
      backgroundFetchGate.withLock { $0.isFetching = false }
      return
    }
    guard let context = context(for: services) else {
      backgroundFetchGate.withLock { $0.isFetching = false }
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.inFlightFetchTask = nil
        self.backgroundFetchGate.withLock { $0.isFetching = false }
      }
      let fetched = await self.fetchAndApply(
        services: services,
        device: device,
        context: context,
        clearBatteryOnFailure: clearBatteryOnFailure
      )
      guard fetched, self.isCurrent(context) else { return }
      await self.evaluateBatteryThresholds(device: device, services: services)
    }
    inFlightFetchTask = task
    await task.value
  }

  private func fetchAndApply(
    services: ServiceContainer,
    device: DeviceDTO?,
    context: ConnectionCallbackContext,
    clearBatteryOnFailure: Bool
  ) async -> Bool {
    do {
      let battery = try await services.settingsService.getBattery()
      guard isCurrent(context) else { return false }
      applyFetchedBattery(battery, device: device)
      return true
    } catch {
      guard isCurrent(context) else { return false }
      let nextAllowed = Date.now.addingTimeInterval(Self.backgroundFailureBackoffSeconds)
      backgroundFetchGate.withLock { $0.nextAllowedDate = nextAllowed }
      if clearBatteryOnFailure, deviceBattery != nil {
        deviceBattery = nil
      }
      return false
    }
  }

  private func evaluateBatteryThresholds(device: DeviceDTO?, services: ServiceContainer) async {
    guard let device, let battery = deviceBattery, battery.isBatteryPresent else { return }
    let percentage = battery.percentage(using: device.activeOCVArray)
    let radioID = device.radioID
    alertTracker.rearmRecovered(percentage: percentage, for: radioID)
    let policy = LowBatteryAlertPolicy.current(defaults: defaults)
    let newlyCrossed = alertTracker.unnotifiedCrossedThresholds(
      percentage: percentage,
      for: radioID,
      policy: policy
    )
    guard !newlyCrossed.isEmpty else { return }
    let notificationService = services.notificationService
    guard notificationService.canPostLowBatteryNotification else { return }
    alertTracker.markNotified(newlyCrossed, for: radioID)
    let posted = await notificationService.postLowBatteryNotification(
      radioID: radioID,
      deviceName: device.nodeName,
      batteryPercentage: percentage
    )
    if !posted {
      alertTracker.unmarkNotified(newlyCrossed, for: radioID)
    }
  }
}
