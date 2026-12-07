import CoreLocation
import MapKit
import MC1Services
import MeshCore
import MessagingUI
import OSLog
import SwiftData
import SwiftUI
import TipKit
import UserNotifications

/// Simplified app-wide state management.
/// Composes ConnectionManager for connection lifecycle.
/// Handles only UI state, navigation, and notification wiring.
@Observable
@MainActor
final class AppState {
  // MARK: - Logging

  let logger = Logger(subsystem: "com.mc1", category: "AppState")

  // MARK: - Location

  /// App-wide location service for permission management
  let locationService: LocationService

  // MARK: - Offline Maps

  /// Offline map pack management and network monitoring
  let offlineMapService: OfflineMapService

  // MARK: - Chat Drafts

  /// Disk-backed store for unsent chat-composer text. Recreated on
  /// before-first-unlock, but reads the same `UserDefaults` key, so the fresh
  /// instance recovers every persisted draft — no in-memory-lifetime dependency.
  private let draftStore: DraftStore

  /// One live editor per conversation opened on this AppState. Repeated lookups
  /// return the same instance until that conversation's editor is retired.
  @ObservationIgnored private var chatDraftEditors: [ChatConversationID: ChatDraftEditor] = [:]
  @ObservationIgnored private var pendingDirectReplies: [UUID: String] = [:]

  func savePendingDirectReply(_ text: String, forContactID contactID: UUID) {
    pendingDirectReplies[contactID] = text
  }

  func consumePendingDirectReply(forContactID contactID: UUID) -> String? {
    pendingDirectReplies.removeValue(forKey: contactID)
  }

  func chatDraftEditor(for id: ChatConversationID) -> ChatDraftEditor {
    if let editor = chatDraftEditors[id] {
      return editor
    }
    let editor = ChatDraftEditor(conversationID: id, store: draftStore)
    chatDraftEditors[id] = editor
    return editor
  }

  func applyPendingDirectReply(contactID: UUID, to editor: ChatDraftEditor) {
    editor.importPendingReply {
      consumePendingDirectReply(forContactID: contactID)
    }
  }

  /// Clears live and saved drafts for backup-affected channel slots. Editors stay
  /// so a later keystroke starts a new draft.
  func resetChannelDrafts(slotsByRadio: [UUID: Set<UInt8>]) {
    for (radioID, indices) in slotsByRadio {
      for index in indices {
        let id = ChatConversationID.channel(radioID: radioID, channelIndex: index)
        chatDraftEditors[id]?.reset()
      }
    }
    draftStore.clearChannelDrafts(slotsByRadio: slotsByRadio)
  }

  func flushChatDrafts() {
    for editor in chatDraftEditors.values {
      editor.flush()
    }
  }

  func retireChatDraftEditor(for id: ChatConversationID) {
    chatDraftEditors.removeValue(forKey: id)?.retire()
  }

  /// Best available location for proximity-based disambiguation.
  var bestAvailableLocation: CLLocation? {
    if let phoneLocation = locationService.currentLocation {
      return phoneLocation
    }
    guard let device = connectedDevice, device.hasLocation else {
      return nil
    }
    return CLLocation(latitude: device.latitude, longitude: device.longitude)
  }

  /// The connected radio's own coordinate when it has one, otherwise the phone's.
  static func radioLocation(device: DeviceDTO?, phone: CLLocation?) -> CLLocationCoordinate2D? {
    if let device, device.hasLocation {
      return CLLocationCoordinate2D(latitude: device.latitude, longitude: device.longitude)
    }
    return phone?.coordinate
  }

  var radioLocation: CLLocationCoordinate2D? {
    Self.radioLocation(device: connectedDevice, phone: locationService.currentLocation)
  }

  /// Centers the map on the best available location if one is known, otherwise requests one.
  /// Returns whether the camera was moved, so callers can drive their `isCenteredOnUser` flag.
  @discardableResult
  func centerOnUserLocation(
    span: CLLocationDegrees = 0.02,
    setRegion: (MKCoordinateRegion) -> Void
  ) -> Bool {
    guard let location = bestAvailableLocation else {
      locationService.requestLocation()
      return false
    }
    setRegion(MKCoordinateRegion(
      center: location.coordinate,
      span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
    ))
    return true
  }

  // MARK: - Region preference

  @ObservationIgnored lazy var regionResolver = RegionResolver(location: locationService)

  /// Suppresses the `regionSelection` `didSet` write-back during cold-start load. Without
  /// this, `loadPersistedRegionSelection()` would re-encode the just-read JSON and rewrite
  /// the same bytes to UserDefaults on every launch.
  @ObservationIgnored private var suppressRegionPersist = false

  var regionSelection: RegionSelection? {
    didSet {
      guard !suppressRegionPersist else { return }
      persistRegionSelection()
    }
  }

  private func persistRegionSelection() {
    BackupUserDefaults.persistRegionSelection(regionSelection, to: defaults)
  }

  private func loadPersistedRegionSelection() {
    guard defaults.data(forKey: BackupUserDefaults.regionSelectionKey) != nil else { return }
    guard let decoded = BackupUserDefaults.loadRegionSelection(from: defaults) else {
      logger.warning("Failed to decode persisted region selection — clearing key")
      defaults.removeObject(forKey: BackupUserDefaults.regionSelectionKey)
      return
    }
    suppressRegionPersist = true
    defer { suppressRegionPersist = false }
    regionSelection = decoded
  }

  // MARK: - Connection (via ConnectionManager)

  /// The connection manager for device lifecycle
  let connectionManager: ConnectionManager
  let storeState: StoreState
  let themeService: ThemeService
  let quickRepliesStore: QuickRepliesStore
  private let bootstrapDebugLogBuffer: DebugLogBuffer

  /// Convenience accessors
  var connectionState: MC1Services.DeviceConnectionState {
    connectionManager.connectionState
  }

  var connectedDevice: DeviceDTO? {
    connectionManager.connectedDevice
  }

  /// Checked link while a switch is running, and after a failed attempt until the next connect or an explicit disconnect.
  var connectionLinkSwitch: ConnectionLinkSwitch?

  var services: ServiceContainer? {
    connectionManager.services
  }

  /// Local node name with fallback for display purposes.
  var localNodeName: String {
    connectedDevice?.nodeName ?? "Me"
  }

  /// The sync coordinator for data synchronization
  private(set) var syncCoordinator: SyncCoordinator?

  /// Incremented when services change (device switch, reconnect). Views observe this to reload.
  private(set) var servicesVersion: Int = 0

  /// Identity of the `ServiceContainer` the last `servicesVersion` bump was for,
  /// so redundant re-wires of the same container don't bump it again.
  private var lastBumpedServicesID: ObjectIdentifier?

  // MARK: - Offline Data Access

  /// Process-lifetime coordinator registry. Never nil'd after create — that
  /// would strand a bound view model via `bindCoordinator`'s guard.
  private(set) var chatCoordinatorRegistry: ChatCoordinatorRegistry?

  /// Bumped per channel slot when its occupant changes so an open
  /// `ChatConversationView` can leave and drop its composer.
  private(set) var channelSlotGenerations: [ChatConversationID: Int] = [:]

  /// Re-primes warm chat coordinators when messages arrive for closed
  /// conversations, so a reopen renders the fresh tail on the first frame.
  /// Built lazily by `ensureChatPrewarmRefresher()`.
  @ObservationIgnored var chatPrewarmRefresher: ChatPrewarmRefresher?

  /// Latest view-environment values seen by `chatEnvInputs`, reused when a
  /// background coordinator refresh must bake items with no view in hand.
  @ObservationIgnored var lastChatEnvSnapshot: ChatEnvSnapshot?

  /// Link-preview cache for the background prime paths (navigation prefetch,
  /// arrival-time refresh), which run without a view's environment. Instance
  /// identity is not load-bearing: durable preview state lives in the DB tier
  /// and the shared decoded caches, same as the `\.linkPreviewCache` default.
  @ObservationIgnored lazy var backgroundLinkPreviewCache: any LinkPreviewCaching = LinkPreviewCache()

  /// Measured chat message heights, kept across conversation views so a
  /// reopen skips measuring unchanged messages. Message IDs are unique
  /// across conversations, so one cache serves them all.
  @ObservationIgnored let chatSizeCache = TiledSizeCache<ChatTiledEntry<MessageItem>>()

  /// Radio ID for data access - returns connected device's radio ID or last-connected radio ID for offline browsing
  var currentRadioID: UUID? {
    connectedDevice?.radioID ?? connectionManager.lastConnectedRadioID
  }

  /// Process-lifetime store after a radio has been paired. Nil until then
  /// so never-paired browsing stays empty.
  var offlineDataStore: PersistenceStore? {
    guard connectionManager.lastConnectedDeviceID != nil else { return nil }
    return connectionManager.persistenceStore
  }

  var textRulesPreference: TextRulesPreference? {
    connectionManager.textRulesPreference
  }

  var isTextRulesLoading: Bool {
    connectionManager.isTextRulesLoading
  }

  /// Sole lazy factory for the process-lifetime registry. Bound to the
  /// process store; `wireServicesIfConnected` neither creates nor rebinds it.
  func ensureChatCoordinatorRegistry() -> ChatCoordinatorRegistry? {
    if let chatCoordinatorRegistry { return chatCoordinatorRegistry }
    guard let store = offlineDataStore else { return nil }
    chatCoordinatorRegistry = ChatCoordinatorRegistry(dataStore: store)
    return chatCoordinatorRegistry
  }

  /// Incremented when contacts data changes. Views observe this to reload contact lists.
  var contactsVersion: Int = 0

  /// App ownership lets Refresh finish after the board closes.
  let watchlistRefreshCoordinator = WatchlistRefreshCoordinator()

  /// Incremented when conversations data changes. Views observe this to reload chat lists.
  private(set) var conversationsVersion: Int = 0

  @ObservationIgnored private var pendingConversationsRefresh = false
  @ObservationIgnored private var pendingContactsRefresh = false
  @ObservationIgnored private var unreadRefreshGeneration: UInt64 = 0

  /// Incremented when a remote-node session changes connection state.
  /// `RoomConversationView` observes this counter via `.onChange` to refresh
  /// its session DTO when re-authentication completes.
  private(set) var sessionStateChangeCount: Int = 0

  /// True while a confirmed message-retention prune-and-commit is running on `AppState`.
  var isApplyingMessageRetention = false

  /// Incremented after local retention deletes at least one message so mounted
  /// conversation views refresh without overloading `servicesVersion`.
  var messagesPrunedVersion: Int = 0

  /// Latest non-empty retention prune scope paired with `messagesPrunedVersion`.
  var lastMessagePruneScope: MessageRetentionPruneScope?

  /// Called by `MessageEventDispatcher` when a remote-node session changes
  /// connection state. Bundles refreshing conversations and bumping the
  /// state-change counter so the dispatcher only needs one entry point.
  func handleSessionStateChange() {
    refreshConversations()
    sessionStateChangeCount += 1
  }

  /// Bumps `conversationsVersion` when foregrounded (deferring while backgrounded)
  /// and publishes unread totals to Live Activity while the generation stays current.
  @discardableResult
  func refreshConversations() -> Task<Void, Never> {
    unreadRefreshGeneration &+= 1
    let generation = unreadRefreshGeneration
    if isInForeground {
      conversationsVersion += 1
    } else {
      pendingConversationsRefresh = true
    }
    guard conversationUnreadOperations.shouldPublish(liveActivityManager) else {
      return Task {}
    }
    let capturedServices = services
    let radioID = currentRadioID
    return Task { @MainActor [weak self] in
      guard let self, let capturedServices, let radioID else { return }
      let total = await conversationUnreadOperations.read(capturedServices.dataStore, radioID)
      guard !Task.isCancelled, services === capturedServices,
            currentRadioID == radioID, unreadRefreshGeneration == generation else { return }
      await conversationUnreadOperations.publish(liveActivityManager, total)
    }
  }

  func noteContactsChanged() {
    if isInForeground {
      contactsVersion += 1
    } else {
      pendingContactsRefresh = true
    }
  }

  func flushDeferredViewRefreshes() {
    guard isInForeground else { return }
    if pendingConversationsRefresh {
      pendingConversationsRefresh = false
      conversationsVersion += 1
    }
    if pendingContactsRefresh {
      pendingContactsRefresh = false
      contactsVersion += 1
    }
  }

  /// Bumps observer versions after a store-direct backup import so mounted tabs reload.
  /// Re-reads `regionSelection`, which `init` loads once, and publishes shortcut recipients after that commit.
  @discardableResult
  func notifyDataRestored() -> Task<Void, Never> {
    contactsVersion += 1
    conversationsVersion += 1
    loadPersistedRegionSelection()
    themeService.refreshFromUserDefaults()
    quickRepliesStore.refreshFromUserDefaults()
    // Restore is refused while connected, so this cannot race a live session.
    // Empties entries; the registry stays so later opens mint fresh coordinators.
    chatPrewarmRefresher?.cancelAll()
    chatCoordinatorRegistry?.clear()
    bumpServicesVersion()
    return Task { [weak self] in
      await self?.publishShortcutRecipientsIfChanged(expectedServices: nil)
    }
  }

  /// Bumps `servicesVersion` so observing views re-run `performInitialLoad`.
  func bumpServicesVersion() {
    servicesVersion += 1
    if !isInForeground {
      pendingConversationsRefresh = true
    }
  }

  // MARK: - Connection UI State

  /// Connection UI state (status pills, sync activity, alerts, pairing)
  let connectionUI: ConnectionUIState

  var freshPairingOperation: FreshPairingOperation?
  var freshPairingTask: Task<Void, Never>?
  var freshPairingForegroundRetryTask: Task<Void, Never>?

  var shouldCompleteFreshPairingOnForeground: Bool {
    freshPairingOperation?.phase == .awaitingForegroundRetry
  }

  var isRecoveringPairing: Bool {
    freshPairingOperation?.source == .bondLossRecovery
  }

  /// Battery monitoring (polling, thresholds, low-battery notifications)
  let batteryMonitor = BatteryMonitor()

  /// Live Activity lifecycle (start/update/stop on Lock Screen and Dynamic Island)
  let liveActivityManager = LiveActivityManager()

  /// Task chain that joins each BLE lifecycle transition before starting the next.
  var bleLifecycleTransitionTask: Task<Void, Never>?

  /// Fallback task that re-runs foreground recovery shortly after activation when the
  /// app is still disconnected. Covers edge cases where scene-phase callbacks are missed.
  var activeRecoveryFallbackTask: Task<Void, Never>?

  var staleNodeCleanupTask: Task<Void, Never>?
  var staleNodeCleanupServiceID: ObjectIdentifier?
  var staleNodeCleanupRadioID: UUID?
  var staleNodeCleanupBackoffUntil: [UUID: Date] = [:]
  var cleanRecipientServiceID: ObjectIdentifier?

  @ObservationIgnored var messageRetentionPruneTask: Task<Void, Never>?
  @ObservationIgnored var messageRetentionPruneTaskID: UUID?
  @ObservationIgnored var lastMessageRetentionPruneAt: Date?
  @ObservationIgnored var messageRetentionMutationGeneration: UInt64 = 0
  @ObservationIgnored var isBackupImportActive = false

  /// Offered recipient ids last given to Shortcuts in this process.
  /// Nil until the first publish. A new process starts nil again.
  @ObservationIgnored var lastPublishedRecipientIDs: Set<String>?

  #if DEBUG
    @ObservationIgnored var updateShortcutParametersForTesting: (@MainActor () -> Void)?
    @ObservationIgnored var beforeShortcutRecipientRereadForTesting: (@MainActor () -> Void)?
    @ObservationIgnored var beforeShortcutRecipientCleanupAwaitForTesting: (@MainActor () -> Void)?
  #endif

  /// Task consuming SettingsService event stream, canceled on disconnect
  var settingsEventsTask: Task<Void, Never>?

  private var connectionWiringJob: AppConnectionWiringJob?
  private var wiredConnectionGeneration: UUID?
  var radioWiFiSettingsRevision: UInt64 = 0

  /// Task consuming SyncCoordinator's data event stream, canceled on disconnect
  var syncDataEventsTask: Task<Void, Never>?

  /// Task consuming AdvertisementService's event stream, canceled on disconnect
  var advertisementEventsTask: Task<Void, Never>?

  /// Task consuming RxLogService's entry stream for Live Activity freshness, canceled on disconnect
  var rxLogEventsTask: Task<Void, Never>?
  @ObservationIgnored var rxLogEventsSubscriptionGeneration: UUID?
  @ObservationIgnored private var reportedScenePhase: ScenePhase?

  var effectiveScenePhase: ScenePhase {
    #if DEBUG
      if let scenePhaseOverride { return scenePhaseOverride }
    #endif
    let appPhase: ScenePhase = switch UIApplication.shared.applicationState {
    case .background: .background
    case .inactive: .inactive
    case .active: .active
    @unknown default: .active
    }
    guard let reportedScenePhase else { return appPhase }
    if reportedScenePhase == .background || appPhase == .background { return .background }
    if reportedScenePhase == .inactive || appPhase == .inactive { return .inactive }
    return .active
  }

  var isInForeground: Bool {
    effectiveScenePhase != .background
  }

  func updateScenePhase(_ phase: ScenePhase) {
    reportedScenePhase = phase
    if phase != .background {
      flushDeferredViewRefreshes()
    }
  }

  #if DEBUG
    /// Optional test-only hooks for deterministic lifecycle ordering tests.
    var scenePhaseOverride: ScenePhase?
    var bleEnterBackgroundOverride: (@MainActor () async -> Void)?
    var bleBecomeActiveOverride: (@MainActor () async -> Void)?
    /// Parks power-off cleanup at the Live Activity await. Nil uses the real activity end.
    var powerOffEndActivityOverride: (@MainActor () async -> Void)?
    var connectionWiringAfterCallbacks: (@MainActor (ConnectionSnapshot) async -> Void)?
  #endif

  // MARK: - Onboarding State

  /// Onboarding state (completion flag, navigation path)
  let onboarding: OnboardingState

  // MARK: - What's New

  /// What's New presentation gate (device-local baseline, pending release)
  let whatsNew = WhatsNewState()

  // MARK: - Navigation State

  /// Navigation coordinator (tab selection, pending targets, cross-tab navigation)
  let navigation = NavigationCoordinator()

  // MARK: - UI Coordination

  /// AsyncStream-based distribution of `MessageEvent` to chat and room
  /// consumers. Fed by the service event streams wired in `wireMessageEvents`.
  let messageEventStream = MessageEventStream()

  /// Routes service event streams to `messageEventStream` and the
  /// session-state counter. Lazy because it captures `self` and
  /// `messageEventStream`.
  @ObservationIgnored
  lazy var messageEventDispatcher = MessageEventDispatcher(
    appState: self,
    stream: messageEventStream
  )

  // MARK: - CLI Tool

  /// Persistent CLI tool view model (survives tab switches, reset on device disconnect)
  var cliToolViewModel: CLIToolViewModel?

  /// Trace Path model. Created on first open. `reset()` runs only with the CLI reset.
  var tracePathViewModel: TracePathViewModel?

  /// Node Discovery model. Created on first open. `reset()` runs only with the CLI reset.
  var nodeDiscoveryViewModel: NodeDiscoveryViewModel?

  /// Repeater and room admin models. `reset()` drops them with the other radio-scoped tools.
  let remoteAdminWorkspaces = RemoteAdminWorkspaces()

  /// Tracks the device ID for CLI state - reset CLI when device changes
  private var lastWiredDevice: (deviceID: UUID, radioID: UUID)?

  // MARK: - Status Pill

  /// Setup phases stay visible until the connection is usable; live reception stays quiet.
  var statusPillState: StatusPillState {
    if connectionUI.syncFailedPillVisible {
      return .failed(message: L10n.Localizable.StatusPill.syncFailed)
    }
    let activity = connectionManager.connectionActivity
    if activity?.phase == .reconnecting { return .reconnecting }
    if activity?.phase == .waitingToReconnect { return .waitingToReconnect }
    if connectionState == .connected || connectionState == .syncing,
       connectionUI.currentSyncPhase == .messages, connectionUI.showMessageSyncPill {
      return .syncingMessages
    }
    if connectionUI.showReadyToast, connectionState == .ready {
      return .ready
    }
    if connectionUI.syncActivityCount > 0 || connectionState == .connected || connectionState == .syncing {
      return .syncing
    }
    if connectionState == .connecting {
      return .connecting
    }
    if connectionUI.disconnectedPillVisible {
      return .disconnected
    }
    return .hidden
  }

  /// Whether Settings startup reads should run right now.
  var canRunSettingsStartupReads: Bool {
    if connectionState == .ready { return true }
    return connectionState == .connected && connectionUI.currentSyncPhase == .messages
  }

  @ObservationIgnored let defaults: UserDefaults
  @ObservationIgnored private let isPlaceholder: Bool
  @ObservationIgnored private var hasRequestedStoreLoad = false
  @ObservationIgnored let conversationUnreadOperations: ConversationUnreadOperations

  // MARK: - Initialization

  init(
    modelContainer: ModelContainer,
    isPlaceholder: Bool = false,
    defaults: UserDefaults = .standard,
    injectedConnectionManager: ConnectionManager? = nil,
    injectedConnectionUI: ConnectionUIState? = nil,
    conversationUnreadOperations: ConversationUnreadOperations = .live
  ) {
    self.defaults = defaults
    self.conversationUnreadOperations = conversationUnreadOperations
    self.isPlaceholder = isPlaceholder
    locationService = LocationService(isInert: isPlaceholder)
    offlineMapService = OfflineMapService(isInert: isPlaceholder, defaults: defaults)
    onboarding = OnboardingState(defaults: defaults)
    draftStore = DraftStore(defaults: defaults)

    let store = StoreService(startObservingTransactions: false)
    let theme = ThemeService(store: store, defaults: defaults)
    storeState = StoreState(service: store, defaults: defaults)
    themeService = theme
    quickRepliesStore = QuickRepliesStore(defaults: defaults)

    connectionManager = injectedConnectionManager
      ?? ConnectionManager(modelContainer: modelContainer, defaults: defaults)
    connectionUI = injectedConnectionUI ?? ConnectionUIState()
    connectionUI.hasSystemPairingRegistry = connectionManager.hasSystemPairingRegistry
    batteryMonitor.configure(connectionManager: connectionManager)

    let bootstrapBuffer = DebugLogBuffer(dataStore: connectionManager.persistenceStore)
    bootstrapDebugLogBuffer = bootstrapBuffer
    // The inert environment-default placeholder must not publish the process-global buffer,
    // or it would displace the live one and route logs into a discarded in-memory store.
    if !isPlaceholder {
      DebugLogBuffer.shared = bootstrapBuffer
    }

    // Provide LiveActivityManager with current radio connection state so
    // its restart/recovery/stale paths consult ground truth instead of
    // the LA's last cached `isConnected`. Read from connectionState (a
    // transport-link predicate) rather than connectedDevice: during iOS
    // auto-reconnect connectedDevice is intentionally retained while the
    // transport link is down, and using identity as a liveness signal
    // would resurrect a "Connected" LA mid-reconnect.
    liveActivityManager.connectionStateProvider = { [weak self] in
      self?.connectionState.isConnected ?? false
    }

    // Live radioID for the stale-activity self-heal. Gated on the same
    // transport-link predicate as `connectionStateProvider`, so it returns a
    // radioID only while genuinely connected, never mid-reconnect.
    liveActivityManager.connectedRadioIDProvider = { [weak self] in
      guard let self, self.connectionState.isConnected else { return nil }
      return self.connectedDevice?.radioID
    }
    liveActivityManager.scenePhaseProvider = { [weak self] in
      self?.effectiveScenePhase ?? .background
    }
    liveActivityManager.onActivityStateChanged = { [weak self] _ in
      self?.reconcileLiveActivityMonitoring()
    }
    batteryMonitor.shouldRunRefreshLoopProvider = { [weak self] in
      self?.isInForeground ?? false
    }

    // Wire app state provider for incremental sync support
    connectionManager.appStateProvider = AppStateProviderImpl(
      isInForeground: { [weak self] in self?.isInForeground ?? false }
    )

    // Wire connection ready callback - automatically updates UI when connection completes
    connectionManager.onConnectionReady = { [weak self] snapshot in
      await self?.wireServices(for: snapshot)
    }

    connectionManager.onConnectionBecameUsable = { [weak self] snapshot in
      guard let self, connectionManager.isCurrent(snapshot) else { return }
      connectionUI.showReadyToastBriefly()
    }

    // Wire connection lost callback - updates UI when connection is lost
    connectionManager.onConnectionLost = { [weak self] receipt in
      await self?.handleConnectionLoss(receipt)
    }

    connectionManager.onLastConnectedDeviceCleared = { [weak self] in
      guard let self else { return }
      navigation.clearWatchlistRoot()
      chatPrewarmRefresher?.cancelAll()
      chatCoordinatorRegistry?.clear()
      refreshConversations()
      bumpServicesVersion()
    }

    // Wire auto-reconnect entry callback - reflects an out-of-range drop on the
    // Live Activity immediately, while connectionState is still .connecting.
    connectionManager.onAutoReconnectStarted = { [weak self] receipt in
      guard let self, connectionManager.isCurrent(receipt) else { return }
      recordStaleNodeCleanupInterruptionIfActive()
      cancelStaleNodeCleanup()
      await liveActivityManager.handleConnectionLost { [weak self] in
        self?.connectionManager.isCurrent(receipt) ?? false
      }
    }

    // Wire background auth-failure callback - surfaces guided pairing-failure
    // recovery when an opportunistic reconnect finds the bond invalidated, but
    // only while active so a backgrounded failure can't latch a stale alert.
    connectionManager.onAuthenticationFailure = { [weak self] deviceID in
      self?.handleAuthenticationFailure(
        deviceID: deviceID,
        isAppActive: UIApplication.shared.applicationState == .active
      )
    }

    // Wire device synced callback - runs after sync completes and state is .ready
    connectionManager.onDeviceSynced = { [weak self] snapshot, hasCleanRecipientData in
      guard let self, connectionManager.isCurrent(snapshot) else { return }
      await handleDeviceSynced(hasCleanRecipientData: hasCleanRecipientData)
    }

    connectionManager.onResyncFailed = { [weak self] snapshot in
      guard let self, connectionManager.isCurrent(snapshot) else { return }
      connectionUI.showSyncFailedPill()
    }

    loadPersistedRegionSelection()

    watchlistRefreshCoordinator.configure(
      store: connectionManager.persistenceStore,
      failureStore: WatchlistFailureStore(defaults: defaults),
      now: { Date() },
      onContactsChanged: { [weak self] in
        self?.noteContactsChanged()
      },
      dependencies: WatchlistRefreshCoordinator.Dependencies(
        operations: { [weak self] in
          self?.services.map(WatchlistRefreshCoordinator.Operations.init(services:))
        },
        radioID: { [weak self] in self?.connectedDevice?.radioID },
        selfPublicKey: { [weak self] in self?.connectedDevice?.publicKey },
        connectionState: { [weak self] in self?.connectionState ?? .disconnected },
        sessionIdentity: { [weak self] in
          self?.services.map { ObjectIdentifier($0.session) }
        },
        connectionStates: { [weak self] in
          guard let self else {
            return AsyncStream { $0.finish() }
          }
          return self.connectionManager.subscribeToConnectionState()
        }
      )
    )

    // The placeholder has no scene to navigate and completed onboarding never resumes,
    // so skipping both keeps background launches from touching CoreLocation.
    if !isPlaceholder, !onboarding.hasCompletedOnboarding {
      Task { [regionAlreadySet = regionSelection != nil] in
        guard connectionManager.pairedAccessoriesCount > 0
          || connectionManager.lastConnectedDeviceID != nil else { return }
        let locationStatus = await locationService.resolveAuthorizationStatus()
        let suggested = await onboarding.suggestedStartingPath(
          connectionManager: connectionManager,
          locationAuthorizationStatus: locationStatus,
          regionAlreadySet: regionAlreadySet
        )
        if !suggested.isEmpty {
          onboarding.onboardingPath = suggested
        }
      }
    }
  }

  /// Starts StoreKit work on first foreground entry so background launches never touch it.
  func activateStoreIfNeeded() {
    guard !isPlaceholder else { return }
    storeState.service.startObservingTransactionsIfNeeded()
    #if !SIDELOAD
      guard !hasRequestedStoreLoad, storeState.service.loadState == .idle else { return }
      hasRequestedStoreLoad = true
      Task { await storeState.service.load() }
    #endif
  }

  /// Flushes and retires chat drafts, then cancels `StoreService`'s `Transaction.updates`
  /// listener, which otherwise leaks across a before-first-unlock `AppState` swap.
  /// Connection teardown stays on `ConnectionManager`.
  func shutdown() {
    liveActivityManager.stopObservingDeviceLockState()
    watchlistRefreshCoordinator.shutdown()
    chatPrewarmRefresher?.cancelAll()
    cancelFreshPairingOperation()
    cancelStaleNodeCleanup()
    cancelMessageRetentionPrune()
    flushChatDrafts()
    for editor in chatDraftEditors.values {
      editor.retire()
    }
    chatDraftEditors.removeAll()
    storeState.service.shutdown()
  }

  // MARK: - Lifecycle

  /// Initialize on app launch
  func initialize() async {
    // Decide What's New before activate() can drive any connection alert. The
    // value of `hasCompletedOnboarding` read here is the "was onboarded at
    // launch" signal that distinguishes a brand-new install from an upgrader.
    #if DEBUG
      let isScreenshotMode = ProcessInfo.processInfo.isScreenshotMode
        || ProcessInfo.processInfo.wifiLaunchTarget != nil
    #else
      let isScreenshotMode = false
    #endif
    whatsNew.evaluate(
      isOnboarded: onboarding.hasCompletedOnboarding,
      isScreenshotMode: isScreenshotMode
    )

    // Recover any existing Live Activity before activate() so that onConnectionReady
    // (which fires during activate) finds currentActivity populated and can update it.
    await liveActivityManager.recoverExistingActivity()
    liveActivityManager.startObservingEnablement()
    liveActivityManager.startObservingDeviceLockState()
    await connectionManager.activate()
    // Check if disconnected pill should show (for fresh launch after termination)
    connectionUI.updateDisconnectedPillState(
      connectionState: connectionState,
      lastConnectedDeviceID: connectionManager.lastConnectedDeviceID,
      shouldSuppressDisconnectedPill: connectionManager.shouldSuppressDisconnectedPill
    )
  }

  /// Per-session teardown for connection-loss and explicit disconnect.
  /// Cancels event tasks; the coordinator registry stays so an open chat
  /// keeps its timeline.
  func tearDownAppStateSessionState(clearNavigationLinks: Bool = true) {
    connectionWiringJob?.cancel()
    connectionWiringJob = nil
    wiredConnectionGeneration = nil
    cleanRecipientServiceID = nil
    cancelStaleNodeCleanup()
    settingsEventsTask?.cancel()
    settingsEventsTask = nil
    syncDataEventsTask?.cancel()
    syncDataEventsTask = nil
    advertisementEventsTask?.cancel()
    advertisementEventsTask = nil
    cancelRxLogLiveActivitySubscription()
    chatPrewarmRefresher?.cancelAll()
    messageEventDispatcher.cancelAll()
    if clearNavigationLinks {
      navigation.clearPendingLinks()
    }
    resetRadioScopedToolWorkspaces()
  }

  /// Presents the guided pairing-failure recovery for an invalidated bond, only
  /// while the app is active: a backgrounded failure must not latch a stale alert
  /// for the next foreground, where the reconnect re-surfaces it fresh if still bad.
  func handleAuthenticationFailure(deviceID: UUID, isAppActive: Bool) {
    guard isAppActive else { return }
    connectionUI.presentPairingFailure(.connectionFailed(deviceID: deviceID, underlying: BLEError.authenticationFailed))
  }

  /// Drops per-slot drafts, cached `ChatCoordinator`s, and the selected route.
  /// Coordinators outlive the connection, so without eviction the next occupant renders the prior timeline.
  func handleChannelSlotOccupantChanged(radioID: UUID, indices: Set<UInt8>) async {
    for channelIndex in indices {
      let id = ChatConversationID.channel(radioID: radioID, channelIndex: channelIndex)
      retireChatDraftEditor(for: id)
    }
    draftStore.clearChannelDrafts(radioID: radioID, indices: indices)
    for channelIndex in indices {
      let id = ChatConversationID.channel(radioID: radioID, channelIndex: channelIndex)
      chatPrewarmRefresher?.cancel(for: id)
      chatCoordinatorRegistry?.remove(for: id)
      channelSlotGenerations[id, default: 0] += 1
    }
    if case let .channel(selected) = navigation.chatsSelectedRoute,
       selected.radioID == radioID,
       indices.contains(selected.index) {
      if navigation.pendingScrollTarget?.conversationID == selected.id {
        navigation.clearPendingScrollToMessage()
      }
      navigation.setChatsRoute(nil)
    }
    refreshConversations()
    if let notificationService = services?.notificationService, !indices.isEmpty {
      await notificationService.removeDeliveredNotifications(forChannelIndices: indices, radioID: radioID)
      notificationService.scheduleBadgeUpdate()
    }
  }

  private func resetRadioScopedToolWorkspaces() {
    cliToolViewModel?.reset()
    tracePathViewModel?.reset()
    nodeDiscoveryViewModel?.reset()
    remoteAdminWorkspaces.reset()
  }

  /// Reuses the installed connection; a loss receipt owns disconnect cleanup.
  func wireServicesIfConnected() async {
    guard let snapshot = connectionManager.currentConnection else { return }
    await wireServices(for: snapshot)
  }

  func wireServices(for snapshot: ConnectionSnapshot) async {
    guard !Task.isCancelled, connectionManager.isCurrent(snapshot) else { return }
    if wiredConnectionGeneration == snapshot.generation {
      await restartLiveActivityIfMissing()
      return
    }
    if let job = connectionWiringJob, job.generation == snapshot.generation {
      await job.wait()
      return
    }
    connectionWiringJob?.cancel()
    let jobID = UUID()
    let job = AppConnectionWiringJob(id: jobID, generation: snapshot.generation) { [weak self] in
      guard let self else { return }
      defer {
        if connectionWiringJob?.id == jobID { connectionWiringJob = nil }
      }
      guard !Task.isCancelled, connectionManager.isCurrent(snapshot) else { return }
      await performConnectionWiring(snapshot)
      guard !Task.isCancelled, connectionManager.isCurrent(snapshot) else { return }
      wiredConnectionGeneration = snapshot.generation
    }
    connectionWiringJob = job
    await job.wait()
  }

  func handleConnectionLoss(_ receipt: ConnectionLossReceipt) async {
    guard connectionManager.isCurrent(receipt) else { return }
    recordStaleNodeCleanupInterruptionIfActive()
    reconcileConnectionLinkSwitch()
    tearDownAppStateSessionState(clearNavigationLinks: receipt.retiredGeneration != nil)
    syncCoordinator = nil
    connectionUI.handleDisconnect(
      connectionState: connectionState,
      lastConnectedDeviceID: connectionManager.lastConnectedDeviceID,
      shouldSuppressDisconnectedPill: connectionManager.shouldSuppressDisconnectedPill
    )
    batteryMonitor.stop()
    batteryMonitor.clearThresholds()
    BatteryRefreshScheduler.cancelPending()
    lastBumpedServicesID = nil
    // Refresh the active timeline from storage to pick up status changes made during retirement.
    bumpServicesVersion()
    await liveActivityManager.handleConnectionLost { [weak self] in
      self?.connectionManager.isCurrent(receipt) ?? false
    }
  }

  private func performConnectionWiring(_ snapshot: ConnectionSnapshot) async {
    let context = ConnectionCallbackContext(snapshot)
    let services = snapshot.services
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    reconcileConnectionLinkSwitch()
    if syncCoordinator !== services.syncCoordinator {
      connectionUI.resetSyncState()
      syncCoordinator = services.syncCoordinator
    }
    connectionUI.clearPairingFailure()
    await connectionUI.wireCallbacks(snapshot: snapshot, connectionManager: connectionManager)
    #if DEBUG
      await connectionWiringAfterCallbacks?(snapshot)
    #endif
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }

    if let previous = lastWiredDevice,
       snapshot.device.id != previous.deviceID || snapshot.device.radioID != previous.radioID {
      resetRadioScopedToolWorkspaces()
      navigation.clearPerRadioSelection(preservingConnection: connectionLinkSwitch?.target != nil)
    }
    lastWiredDevice = (snapshot.device.id, snapshot.device.radioID)
    tracePathViewModel?.reattachIfWaiting()
    nodeDiscoveryViewModel?.reattachIfWaiting()
    let radioID = snapshot.device.radioID
    await remoteAdminWorkspaces.rebind(
      radioID: radioID,
      repeaterAdminService: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.services.repeaterAdminService
      },
      roomAdminService: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.services.roomAdminService
      },
      contactService: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.services.contactService
      },
      nodeSnapshotService: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.services.nodeSnapshotService
      },
      deviceHashSize: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.device.hashSize
      },
      remoteNodeService: { [weak self] in
        guard let self, context.isCurrent(self.connectionManager) else { return nil }
        return self.connectionSnapshot(for: radioID)?.services.remoteNodeService
      },
      dataStore: { [weak self] in self?.offlineDataStore },
      connectionState: { [weak self] in self?.connectionState ?? .disconnected },
      isCurrent: { [weak self] in
        guard let self else { return false }
        return !Task.isCancelled && context.isCurrent(self.connectionManager)
      }
    )
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    await InlineImageCache.shared.attachDimensionsStore(services.inlineImageDimensionsStore)
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    if snapshot.device.id == MockDataProvider.simulatorDeviceID {
      DemoInlineImageSeeder.seed()
    }

    wireSyncDataEvents(snapshot: snapshot)
    await wireSettingsEventStream(snapshot: snapshot)
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    await wireDeviceUpdateCallbacks(snapshot: snapshot)
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    wireMessageEvents(snapshot: snapshot)
    await wireLiveActivityCallbacks(snapshot: snapshot)
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    wireRxLogMonitor(snapshot: snapshot)
    await services.channelService.setSlotOccupantChangedHandler { [weak self] radioID, indices in
      await self?.handleChannelSlotOccupantChanged(radioID: radioID, indices: indices)
    }
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }

    let servicesID = ObjectIdentifier(services)
    if lastBumpedServicesID != servicesID {
      lastBumpedServicesID = servicesID
      bumpServicesVersion()
    }
    services.notificationService.setStringProvider(NotificationStringProviderImpl())
    await services.notificationService.setup()
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    let capturedRadioID = snapshot.device.radioID
    services.notificationService.getBadgeCount = { [weak self, dataStore = services.dataStore] in
      let radioID = await MainActor.run {
        guard let self, context.isCurrent(self.connectionManager) else { return UUID?.none }
        return capturedRadioID
      }
      guard let radioID else { return (contacts: 0, channels: 0, rooms: 0) }
      return await (try? dataStore.getTotalUnreadCounts(radioID: radioID)) ?? (contacts: 0, channels: 0, rooms: 0)
    }
    services.notificationService.scheduleBadgeUpdate { [weak self] in
      guard let self else { return false }
      return context.isCurrent(connectionManager)
    }
    guard !Task.isCancelled, context.isCurrent(connectionManager) else { return }
    configureNotificationHandlers()
    batteryMonitor.start(services: services, device: snapshot.device)
  }

  // MARK: - Stale Node Cleanup

  private static let staleNodeCleanupCooldown: TimeInterval = 3 * 60 * 60
  static let staleNodeCleanupRetryCooldown: TimeInterval = 15 * 60

  func cancelStaleNodeCleanup() {
    staleNodeCleanupTask?.cancel()
    staleNodeCleanupTask = nil
    staleNodeCleanupServiceID = nil
    staleNodeCleanupRadioID = nil
  }

  private func recordStaleNodeCleanupBackoff(for radioID: UUID) {
    staleNodeCleanupBackoffUntil[radioID] = Date().addingTimeInterval(Self.staleNodeCleanupRetryCooldown)
  }

  private func recordStaleNodeCleanupInterruptionIfActive() {
    guard staleNodeCleanupTask != nil,
          let radioID = staleNodeCleanupRadioID,
          !connectionManager.shouldSuppressDisconnectedPill else { return }
    recordStaleNodeCleanupBackoff(for: radioID)
    logger.warning(
      "Stale node cleanup interrupted by connection loss; backing off for \(Int(Self.staleNodeCleanupRetryCooldown))s"
    )
  }

  /// Runs automatic cleanup of stale non-favorite nodes if the threshold is configured.
  /// - Parameters:
  ///   - force: When `true`, skips the cooldown and replaces a running cleanup.
  ///   - publishRecipients: When `true`, publish shortcut recipients after `removeStaleNodes` returns.
  /// - Returns: Whether this call stored a new cleanup task.
  @discardableResult
  func performStaleNodeCleanup(force: Bool = false, publishRecipients: Bool = false) -> Bool {
    let threshold = defaults.integer(forKey: AppStorageKey.autoDeleteStaleNodesDays.rawValue)
    guard threshold > 0 else {
      cancelStaleNodeCleanup()
      return false
    }
    guard isInForeground else { return false }
    guard let services = connectionManager.services,
          let radioID = connectionManager.connectedDevice?.radioID else { return false }
    let serviceID = ObjectIdentifier(services)
    guard force || staleNodeCleanupTask == nil || staleNodeCleanupServiceID != serviceID else { return false }

    if force {
      staleNodeCleanupBackoffUntil.removeValue(forKey: radioID)
    } else {
      if let retryAt = staleNodeCleanupBackoffUntil[radioID], Date() < retryAt {
        logger.debug("Stale node cleanup skipped — retry backoff active")
        return false
      }
      let lastRunTimestamp = defaults.double(forKey: AppStorageKey.lastStaleCleanupDate.rawValue)
      let lastRun = lastRunTimestamp > 0 ? Date(timeIntervalSinceReferenceDate: lastRunTimestamp) : Date.distantPast
      guard Date().timeIntervalSince(lastRun) >= Self.staleNodeCleanupCooldown else {
        logger.debug("Stale node cleanup skipped — cooldown not expired")
        return false
      }
    }

    let previousTask = staleNodeCleanupTask
    previousTask?.cancel()
    staleNodeCleanupServiceID = serviceID
    staleNodeCleanupRadioID = radioID
    staleNodeCleanupTask = Task {
      await previousTask?.value
      defer {
        // A replacement cancels this run before storing its task, so only an
        // uncancelled finish clears the handle.
        if !Task.isCancelled {
          staleNodeCleanupTask = nil
          staleNodeCleanupServiceID = nil
          staleNodeCleanupRadioID = nil
        }
      }
      guard !Task.isCancelled, connectionManager.services === services else { return }
      do {
        let result = try await connectionManager.removeStaleNodes(
          olderThanDays: threshold,
          shouldContinue: { [weak self] in self?.isInForeground ?? false }
        )
        let stoppedOnErrorOrDrop = result.removed < result.total || connectionManager.services !== services
        if !Task.isCancelled, stoppedOnErrorOrDrop, !connectionManager.shouldSuppressDisconnectedPill {
          recordStaleNodeCleanupBackoff(for: radioID)
        }
        guard !Task.isCancelled, connectionManager.services === services else { return }
        if result.removed == result.total, result.deferredCount == 0 {
          defaults.set(Date().timeIntervalSinceReferenceDate, forKey: AppStorageKey.lastStaleCleanupDate.rawValue)
          staleNodeCleanupBackoffUntil.removeValue(forKey: radioID)
        } else if result.removed == result.total, result.deferredCount > 0, isInForeground {
          recordStaleNodeCleanupBackoff(for: radioID)
        }
        if result.total > 0 || result.deferredCount > 0 {
          logger.info(
            "Stale node cleanup: removed \(result.removed) of \(result.total) nodes older than \(threshold) days (deferred: \(result.deferredCount))"
          )
        } else {
          logger.debug("Stale node cleanup: no stale nodes found")
        }
        if publishRecipients {
          await publishShortcutRecipientsIfChanged(expectedServices: services)
        }
      } catch is CancellationError {
        return
      } catch {
        if !Task.isCancelled, !connectionManager.shouldSuppressDisconnectedPill {
          recordStaleNodeCleanupBackoff(for: radioID)
        }
        logger.warning("Stale node cleanup failed: \(error.localizedDescription)")
      }
    }
    return true
  }

  // MARK: - Onboarding

  func completeOnboarding() {
    onboarding.completeOnboarding()
    Task {
      try? await Task.sleep(for: .seconds(1.5))
      await donateDeviceMenuTipIfOnValidTab()
    }
  }

  /// Donates the tip if on a valid tab, otherwise marks it pending.
  /// Thin coordinator that reads from both navigation and onboarding concerns.
  func donateDeviceMenuTipIfOnValidTab() async {
    if navigation.isOnValidTabForDeviceMenuTip {
      navigation.pendingDeviceMenuTipDonation = false
      await DeviceMenuTip.hasCompletedOnboarding.donate()
    } else {
      navigation.pendingDeviceMenuTipDonation = true
    }
  }

  #if DEBUG
    /// Test helper: Overrides BLE lifecycle operations for deterministic ordering tests.
    func setBLELifecycleOverridesForTesting(
      enterBackground: (@MainActor () async -> Void)? = nil,
      becomeActive: (@MainActor () async -> Void)? = nil
    ) {
      bleEnterBackgroundOverride = enterBackground
      bleBecomeActiveOverride = becomeActive
    }
  #endif
}

// MARK: - Preview Support

extension AppState {
  /// Creates an AppState for previews using an in-memory container
  @MainActor
  convenience init(defaults: UserDefaults = .standard) {
    self.init(modelContainer: Self.makeInMemoryContainer(), defaults: defaults)
  }

  /// In-memory container over the canonical `PersistenceStore.schema`, shared by preview and
  /// placeholder instances. Built directly rather than via `createContainer(inMemory:)`, which
  /// interns its container and would share one store across otherwise independent instances.
  private static func makeInMemoryContainer() -> ModelContainer {
    let config = ModelConfiguration(isStoredInMemoryOnly: true)
    // swiftlint:disable:next force_try
    return try! ModelContainer(for: PersistenceStore.schema, configurations: [config])
  }

  /// Shared inert stand-in backing the `appState` environment default. Built once and never
  /// wired to a connection: its services are nil, and it publishes no process-global state.
  static let placeholder = makePlaceholder()

  private static func makePlaceholder() -> AppState {
    let state = AppState(modelContainer: makeInMemoryContainer(), isPlaceholder: true)
    // The placeholder never runs a scene, so release anything its init started.
    state.shutdown()
    return state
  }
}

// A hand-written key rather than `@Entry`: the macro expands `defaultValue` into a computed
// property, which for a class type SwiftUI flags as reallocating on every read. A stored
// `static let` returns the one shared placeholder and silences that diagnostic.
// swiftformat:disable environmentEntry
private struct AppStateKey: EnvironmentKey {
  static let defaultValue = MainActor.assumeIsolated { AppState.placeholder }
}

extension EnvironmentValues {
  /// Inert stand-in returned when a view reads `appState` outside a configured scene, such as
  /// an app-switcher snapshot. `AppState.placeholder` is shared and never wired to a connection.
  var appState: AppState {
    get { self[AppStateKey.self] }
    set { self[AppStateKey.self] = newValue }
  }
}

// swiftformat:enable environmentEntry
