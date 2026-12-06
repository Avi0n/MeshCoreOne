import CoreLocation
import Foundation
import MapKit
import MC1Services
import OSLog

private let logger = Logger(subsystem: "com.mc1", category: "LiveMap")

@Observable
@MainActor
final class LiveMapViewModel {
  static let maxArrivals = RxLogViewModel.maxEntries
  /// Window the status line counts packets over.
  static let statusWindow: TimeInterval = 5 * 60
  /// Crossing driver cadence while streaks fly or replay plays: sounds land within a frame or two.
  static let driverInterval: Duration = .milliseconds(33)
  /// Cadence with nothing in flight. Crossings are reported by time window, so none are lost, only later.
  static let idleDriverInterval: Duration = .milliseconds(250)
  /// How often the driver drops finished animations and expired trails.
  static let pruneInterval: TimeInterval = 1
  /// How often trail fade opacity updates while trails remain on the map.
  static let trailRefreshInterval: TimeInterval = 2
  /// Widest tick window whose crossings still sound, about four idle driver intervals.
  static let maximumCrossingWindow: TimeInterval = 1

  /// Newest first, capped at `maxArrivals`.
  private(set) var arrivals: [RxLogEntryDTO] = [] {
    didSet { timelineCache = nil }
  }

  /// Arrivals held while paused, oldest first.
  private(set) var pendingArrivals: [RxLogEntryDTO] = []
  var mode: LiveMapMode = .live
  var replaySpeed: LiveMapReplaySpeed = .normal
  var sheetDetent: LiveMapSheetDetent = .collapsed

  var selectedPacketHash: String? {
    didSet {
      guard selectedPacketHash != oldValue else { return }
      selectedArrivals = selectedPacketHash.map { hash in arrivals.filter { $0.packetHash == hash }.reversed() } ?? []
      highlightSelection()
    }
  }

  /// The repeater whose detail sheet is open.
  var selectedRepeaterID: UUID?

  /// Resolved through `nodeIndex`, so an index rebuild refreshes the sheet or drops it.
  var selectedRepeater: MapCalloutSelection? {
    selectedRepeaterID.flatMap(nodeIndex.repeaterSelection(id:))
  }

  /// Snapshot of the selected packet's arrivals, first heard first, so the detail survives the cap.
  private(set) var selectedArrivals: [RxLogEntryDTO] = []

  /// In memory only, separate from `RxLogFilter`.
  var hiddenPayloadTypes: Set<PayloadType> = [] {
    didSet {
      timelineCache = nil
      if hiddenPayloadTypes != oldValue {
        dismissOutlierNotice()
      }
    }
  }

  var scheduler = LiveMapAnimationScheduler()
  private(set) var isWorkspaceActive = true
  private(set) var trailDisplayDate: Date

  // MARK: - Camera

  /// The map applies this region only when `cameraRegionVersion` changes.
  var cameraRegion: MKCoordinateRegion?
  private(set) var cameraRegionVersion = 0
  private(set) var outlierNotice: MapOutlierNotice?
  @ObservationIgnored var hasFramedRadio = false
  @ObservationIgnored var hasFramedRepeaters = false
  /// Set by a user pan or zoom, cleared by the next camera command.
  @ObservationIgnored private(set) var isCameraUserMoved = false
  /// Handed to a rebuilt map so a layout change keeps the user's pan and zoom.
  @ObservationIgnored let viewportHandoff = MapViewportHandoff()

  // MARK: - Index and Route Cache

  var nodeIndex = LiveMapNodeIndex.empty
  var indexVersion = 0
  @ObservationIgnored var indexRadioID: UUID?
  @ObservationIgnored var requestedIndexKey: LiveMapIndexKey?
  @ObservationIgnored var routeCache: [UUID: LiveMapRoute] = [:]
  @ObservationIgnored var routeCacheKey = LiveMapRouteCacheKey(indexVersion: 0, anchor: nil)

  // MARK: - Driver State

  @ObservationIgnored var lastTick: Date?
  @ObservationIgnored var lastPrune: Date?
  @ObservationIgnored var lastTrailRefresh: Date?
  @ObservationIgnored var replayFedThrough: Date?
  @ObservationIgnored var rateBeforeDeactivation: Double?
  /// The rate a playing replay had when the user took hold of the ruler.
  @ObservationIgnored var rateBeforeScrub: Double?
  /// Where a rest on the ruler's Now edge returns: Live, or paused if Replay began there.
  @ObservationIgnored var modeBeforeReplay: LiveMapMode = .live
  /// Rebuilt on first read after `arrivals` or `hiddenPayloadTypes` change.
  @ObservationIgnored var timelineCache: LiveMapTimelineModel?
  /// Distinguishes replay passes and selection highlights from live arrivals in the scheduler.
  @ObservationIgnored var animationPass = 0

  /// Receives crossings as time passes them, with that tick's in-flight count and radio position,
  /// so the handler never needs to capture this view model.
  @ObservationIgnored var crossingHandler: (
    ([LiveMapAnimationScheduler.Crossing], _ packetsInFlight: Int, _ radioLocation: CLLocationCoordinate2D?) -> Void
  )?

  #if DEBUG
    @ObservationIgnored var fetchIndexNodesForTesting: (
      @MainActor (UUID) async throws -> (contacts: [ContactDTO], discovered: [DiscoveredNodeDTO])
    )?
  #endif

  @ObservationIgnored let now: () -> Date
  @ObservationIgnored private let subscription = RxLogSubscription()

  init(now: @escaping () -> Date = Date.init) {
    self.now = now
    trailDisplayDate = now()
  }

  func updateTrailDisplayDate(_ date: Date) {
    trailDisplayDate = date
  }

  // MARK: - Dependencies

  private var rxLogServiceProvider: @MainActor () -> RxLogService? = { nil }
  private var dataStoreProvider: @MainActor () -> (any PersistenceStoreProtocol)? = { nil }
  private var radioIDProvider: @MainActor () -> UUID? = { nil }
  private var radioLocationProvider: @MainActor () -> CLLocationCoordinate2D? = { nil }

  private var rxLogService: RxLogService? {
    rxLogServiceProvider()
  }

  var dataStore: (any PersistenceStoreProtocol)? {
    dataStoreProvider()
  }

  var radioID: UUID? {
    radioIDProvider()
  }

  /// The radio's own position, falling back to the phone's.
  var radioLocation: CLLocationCoordinate2D? {
    radioLocationProvider()
  }

  /// Each provider is read live at its point of use; nil means disconnected.
  func configure(
    rxLogService: @escaping @MainActor () -> RxLogService?,
    dataStore: @escaping @MainActor () -> (any PersistenceStoreProtocol)?,
    radioID: @escaping @MainActor () -> UUID?,
    radioLocation: @escaping @MainActor () -> CLLocationCoordinate2D?
  ) {
    rxLogServiceProvider = rxLogService
    dataStoreProvider = dataStore
    radioIDProvider = radioID
    radioLocationProvider = radioLocation
  }

  // MARK: - Camera Commands

  func setCamera(_ region: MKCoordinateRegion, clearsOutlierNotice: Bool = true) {
    if clearsOutlierNotice {
      outlierNotice = nil
    }
    cameraRegion = region
    cameraRegionVersion += 1
    isCameraUserMoved = false
  }

  /// Reapplies the last camera command after the viewport changes, unless the user has moved the map since.
  func reapplyCameraIfUntouched() {
    guard !isCameraUserMoved, let cameraRegion else { return }
    setCamera(cameraRegion, clearsOutlierNotice: false)
  }

  /// Stores a finished user pan or zoom without bumping `cameraRegionVersion`,
  /// which would push the same region back into the map.
  func acceptUserCameraRegion(_ region: MKCoordinateRegion) {
    outlierNotice = nil
    cameraRegion = region
    isCameraUserMoved = true
  }

  func setOutlierNotice(_ notice: MapOutlierNotice?) {
    outlierNotice = notice
  }

  func showAllFromOutlierNotice() {
    guard let notice = outlierNotice else { return }
    outlierNotice = nil
    setCamera(notice.fullRegion)
  }

  func dismissOutlierNotice() {
    outlierNotice = nil
  }

  // MARK: - Live and Paused

  func togglePause() {
    switch mode {
    case .live:
      mode = .paused
    case .paused:
      mode = .live
      flushPending()
    case .replay:
      break
    }
  }

  func flushPending() {
    guard !pendingArrivals.isEmpty else { return }
    let pending = pendingArrivals
    pendingArrivals.removeAll()

    let keepExisting = max(0, Self.maxArrivals - pending.count)
    if !routeCache.isEmpty {
      for removed in arrivals.dropFirst(keepExisting) where removed.packetHash != selectedPacketHash {
        routeCache.removeValue(forKey: removed.id)
      }
    }

    var merged: [RxLogEntryDTO] = []
    merged.reserveCapacity(min(pending.count + arrivals.count, Self.maxArrivals))
    merged.append(contentsOf: pending.reversed().prefix(Self.maxArrivals))
    merged.append(contentsOf: arrivals.prefix(keepExisting))
    arrivals = merged

    if let selectedHash = selectedPacketHash {
      let matching = pending.filter { $0.packetHash == selectedHash }
      if !matching.isEmpty {
        selectedArrivals.append(contentsOf: matching)
      }
    }
  }

  // MARK: - Workspace Lifecycle

  func deactivate() {
    isWorkspaceActive = false
    outlierNotice = nil
    unsubscribe()
    if var clock = mode.replayClock {
      rateBeforeDeactivation = clock.rate
      clock.setRate(0, at: now())
      mode = .replay(clock)
    }
  }

  func activate() {
    isWorkspaceActive = true
    if var clock = mode.replayClock, let rate = rateBeforeDeactivation {
      clock.setRate(rate, at: now())
      mode = .replay(clock)
    }
    rateBeforeDeactivation = nil
  }

  // MARK: - Subscription

  func subscribe() async {
    unsubscribe()
    guard let service = rxLogService else {
      resetForNewService()
      return
    }
    await subscription.subscribe(
      to: service,
      onServiceChange: { resetForNewService() },
      load: { service in await service.loadExistingEntries() },
      onLoaded: { [weak self] in self?.installLoaded($0) },
      onEntry: { [weak self] in self?.receive($0) }
    )
  }

  func unsubscribe() {
    subscription.unsubscribe()
  }

  /// A new radio's packets must never draw against the previous radio's state.
  private func resetForNewService() {
    outlierNotice = nil
    mode = .live
    rateBeforeDeactivation = nil
    rateBeforeScrub = nil
    modeBeforeReplay = .live
    replayFedThrough = nil
    arrivals.removeAll()
    pendingArrivals.removeAll()
    selectedPacketHash = nil
    selectedRepeaterID = nil
    selectedArrivals = []
    scheduler.removeAll()
    routeCache.removeAll()
    lastTrailRefresh = nil
    trailDisplayDate = now()
    if indexRadioID != radioID {
      installIndex(.empty, radioID: nil)
    }
  }

  private func installLoaded(_ loaded: [RxLogEntryDTO]) {
    let knownIDs = Set(arrivals.map(\.id)).union(pendingArrivals.map(\.id))
    let fresh = loaded.filter { !knownIDs.contains($0.id) }
    guard !fresh.isEmpty else { return }
    arrivals = Array((arrivals + fresh).sorted { $0.receivedAt > $1.receivedAt }.prefix(Self.maxArrivals))
    if let hash = selectedPacketHash {
      selectedArrivals = arrivals.filter { $0.packetHash == hash }.reversed()
    }
  }

  /// A live arrival. Paused holds it; replay stores it without animating.
  func receive(_ entry: RxLogEntryDTO) {
    guard mode != .paused else {
      pendingArrivals.append(entry)
      if pendingArrivals.count > Self.maxArrivals {
        pendingArrivals.removeFirst()
      }
      return
    }
    insertArrival(entry)
    if mode == .live, isWorkspaceActive {
      animate(entry, at: now(), speed: 1)
    }
  }

  private func insertArrival(_ entry: RxLogEntryDTO) {
    arrivals.insert(entry, at: 0)
    if arrivals.count > Self.maxArrivals {
      let removed = arrivals.removeLast()
      if removed.packetHash != selectedPacketHash {
        routeCache.removeValue(forKey: removed.id)
      }
    }
    if entry.packetHash == selectedPacketHash {
      selectedArrivals.append(entry)
    }
  }

  func logIndexFailure(_ error: Error) {
    logger.error("Live Map node index fetch failed: \(error.localizedDescription)")
  }
}
