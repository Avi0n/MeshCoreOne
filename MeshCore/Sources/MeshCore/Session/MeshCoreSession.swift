// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
#if canImport(os)
  import os
#endif

/// Main session actor for MeshCore device communication.
///
/// `MeshCoreSession` coordinates all communication with a MeshCore mesh networking device
/// over a transport layer (typically Bluetooth LE). It provides high-level APIs for:
///
/// - **Connection management**: Start and stop device sessions
/// - **Contact discovery**: Query and manage the device's contact list
/// - **Messaging**: Send and receive messages to/from mesh contacts
/// - **Device configuration**: Set device name, coordinates, radio parameters
/// - **Telemetry**: Request sensor data and device statistics
///
/// ## Usage
///
/// ```swift
/// // Create a session with a transport
/// let transport = WiFiTransport()
/// await transport.setConnectionInfo(host: "192.168.1.100", port: 5000)
/// let session = MeshCoreSession(transport: transport)
///
/// // Connect and start the session
/// try await session.start()
///
/// // Get contacts from the device
/// let contacts = try await session.getContacts()
///
/// // Send a message to a contact
/// if let contact = contacts.first {
///     let result = try await session.sendMessage(
///         to: contact.publicKey,
///         text: "Hello from Swift!"
///     )
/// }
///
/// // Stop when done
/// await session.stop()
/// ```
///
/// ## Event Streaming
///
/// Subscribe to device events using the async event stream:
///
/// ```swift
/// Task {
///     for await event in await session.events() {
///         switch event {
///         case .contactMessageReceived(let msg):
///             print("Message: \(msg.text)")
///         case .advertisement(let publicKey):
///             print("Saw advertisement from \(publicKey.hexString)")
///         default:
///             break
///         }
///     }
/// }
/// ```
///
/// ## Thread Safety
///
/// `MeshCoreSession` is an actor, ensuring all operations are serialized and thread-safe.
/// All public methods are async and can be called safely from any context.
///
/// ## Testing
///
/// Inject a custom `Clock` to control timing in tests:
///
/// ```swift
/// let testClock = TestClock()
/// let session = MeshCoreSession(
///     transport: MockTransport(),
///     clock: testClock
/// )
/// ```
public actor MeshCoreSession: MeshCoreSessionProtocol {
  // MARK: - Properties

  let logger = Logger(subsystem: "MeshCore", category: "Session")
  let gateLogger = Logger(subsystem: "MeshCore", category: "MeshRequestGate")

  let transport: any MeshTransport
  let configuration: SessionConfiguration
  public nonisolated let clock: any Clock<Duration>
  let radioCLICorrelationScope: RadioCLICorrelationScope
  let dispatcher = EventDispatcher()
  let requestResponseSerializer = RequestResponseSerializer()
  let meshRequestGate: MeshRequestGate
  /// Password SHA256 digests of unconsumed login attempts per 4-byte contact prefix.
  var unconsumedLoginDigests: [Data: Set<Data>] = [:]

  /// Serializes full and granular configuration writes through their cache refresh.
  /// This is separate from the nonreentrant serializer used by each wire exchange.
  let otherParamsSerializer = RequestResponseSerializer()

  // State
  var contactManager = ContactManager()
  var selfInfo: SelfInfo?
  private var cachedTime: Date?

  /// Returns the device's self info after session start.
  ///
  /// This is populated after `start()` completes successfully.
  public var currentSelfInfo: SelfInfo? {
    selfInfo
  }

  /// Returns the last known device time.
  ///
  /// This is updated when the device reports its current time. Returns `nil` if
  /// the time has not been queried. Use ``getTime()`` to explicitly request it.
  public var deviceTime: Date? {
    cachedTime
  }

  private var isRunning = false
  var identityImportInProgress = false
  var identityImportHasStarted = false
  private var isStarting = false
  private var isStopped = false
  private var retiredWorkers: [Task<Void, Never>] = []
  private var stopTask: Task<Void, Never>?
  private var transportCloseTask: Task<Void, Never>?

  /// False after `stop()`. `performBinaryExchange`, `sendAndMatch`, and `performGetMessage`
  /// read this so a stopped session does not send or report a radio timeout.
  var sessionIsRunning: Bool {
    isRunning
  }

  private var receiveTask: Task<Void, Never>?
  private var autoMessageFetchTask: Task<Void, Never>?
  private var autoMessageDrainTask: Task<Void, Never>?
  private var autoContactRefreshTask: Task<Void, Never>?
  private var isAutoFetchingMessages = false
  private(set) var isMessageFetchingSuspended = false
  private var autoMessageDrainRequested = false
  private var autoContactRefreshRequested = false
  var inFlightGetMessage: Task<MessageResult, Error>?
  var getMessageCallerCountForTest = 0
  private(set) var processedMessagesWaitingCountForTest = 0
  /// Channel info frames handed to subscribers. A pipeline idle sleep is safe to elapse only after this catches the yielded frames.
  private(set) var dispatchedChannelInfoCountForTest = 0

  // MARK: - Connection State

  private var _connectionState: ConnectionState = .disconnected
  private var connectionStateContinuations: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]

  /// Provides an observable connection state stream for UI binding.
  ///
  /// The stream yields the current state immediately upon subscription,
  /// and then yields subsequent state changes as they occur.
  public var connectionState: AsyncStream<ConnectionState> {
    AsyncStream { continuation in
      let id = UUID()
      // Yield current state immediately. The build closure runs on the actor,
      // so registering synchronously here means no transition can slip in
      // between the first yield and registration.
      continuation.yield(_connectionState)
      connectionStateContinuations[id] = continuation
      continuation.onTermination = { _ in
        Task { await self.removeConnectionStateContinuation(id: id) }
      }
    }
  }

  private func removeConnectionStateContinuation(id: UUID) {
    connectionStateContinuations.removeValue(forKey: id)
  }

  private func updateConnectionState(_ state: ConnectionState) {
    logger.info("Session connection state -> \(String(describing: state))")
    _connectionState = state
    for continuation in connectionStateContinuations.values {
      continuation.yield(state)
    }
  }

  // MARK: - Lifecycle

  /// Creates a new MeshCore session.
  ///
  /// The session is created in a disconnected state. Call ``start()`` to connect
  /// to the device and begin communication.
  ///
  /// - Parameters:
  ///   - transport: The transport layer for device communication (e.g., ``WiFiTransport``).
  ///   - configuration: Session configuration options. Defaults to ``SessionConfiguration/default``.
  ///   - clock: The clock for timing operations. Defaults to `ContinuousClock` for production use.
  ///            Inject a test clock for deterministic testing of timeouts.
  public init(
    transport: any MeshTransport,
    configuration: SessionConfiguration = .default,
    clock: (any Clock<Duration>)? = nil,
    radioCLICorrelationScope: RadioCLICorrelationScope = RadioCLICorrelationScope()
  ) {
    self.transport = transport
    self.configuration = configuration
    self.clock = clock ?? ContinuousClock()
    self.meshRequestGate = MeshRequestGate(clock: self.clock)
    self.radioCLICorrelationScope = radioCLICorrelationScope
  }

  /// Connects to the device and starts the session.
  ///
  /// This method performs the following steps:
  /// 1. Connects via the transport layer
  /// 2. Sends the `appStart` command to initialize communication
  /// 3. Receives device self-info (public key, name, capabilities)
  /// 4. Starts the background receive loop for incoming data
  ///
  /// The session becomes ready for use after this method returns successfully.
  /// Subscribe to events via ``events()`` to receive incoming messages and notifications.
  ///
  /// - Parameter reconnectingAttempt: When non-nil, publishes `.reconnecting(attempt:)`
  ///   instead of `.connecting` before establishing the transport/session.
  /// - Parameter disconnectTransportOnFailure: When `false`, a failed `appStart`
  ///   handshake unwinds the session without disconnecting the transport. Pass
  ///   `false` when the caller does not own the link — e.g. a session rebuild over
  ///   a transport that an OS-level reconnect is still recovering.
  /// - Throws: ``MeshTransportError`` if the transport connection fails.
  ///           ``MeshCoreError/timeout`` if the device doesn't respond to appStart.
  public func start(reconnectingAttempt: Int? = nil, disconnectTransportOnFailure: Bool = true) async throws {
    guard !isStopped, !isStarting else { throw CancellationError() }
    // Guard against being called multiple times
    if isRunning {
      logger.warning("Session already running - skipping redundant start()")
      return
    }
    isStarting = true
    defer { isStarting = false }

    isMessageFetchingSuspended = false
    logger.info("Starting MeshCore session...")
    if let reconnectingAttempt {
      updateConnectionState(.reconnecting(attempt: max(1, reconnectingAttempt)))
    } else {
      updateConnectionState(.connecting)
    }
    logger.info("Connecting via transport...")
    do {
      try await transport.connect()
      guard !isStopped else { throw CancellationError() }
    } catch {
      guard !isStopped else { throw CancellationError() }
      logger.warning("Transport connection failed: \(error.localizedDescription)")
      updateConnectionState(.failed(error as? MeshTransportError ?? .connectionFailed(error.localizedDescription)))
      throw error
    }
    isRunning = true
    updateConnectionState(.connected)

    // Start receiving data with weak self to prevent retain cycle
    receiveTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      await receiveLoop()
    }

    // Send appstart
    logger.info("Sending appStart command...")
    do {
      let info = try await sendAppStart()
      guard !isStopped else { throw CancellationError() }
      selfInfo = info
    } catch {
      guard !isStopped else { throw CancellationError() }
      // Unwind the half-started session so a retry start() runs the full
      // handshake instead of hitting the isRunning guard and no-opping.
      logger.warning("appStart failed: \(error.localizedDescription)")
      isRunning = false
      receiveTask?.cancel()
      if let receiveTask { retiredWorkers.append(receiveTask) }
      receiveTask = nil
      if disconnectTransportOnFailure {
        await transport.disconnect()
      }
      updateConnectionState(.failed(error as? MeshTransportError ?? .connectionFailed(error.localizedDescription)))
      throw error
    }
    logger.info("MeshCore session started")
  }

  /// Stops this session permanently; leave the transport open when its owner outlives this session.
  /// Revoke the binding before `drainExchanges` so admitted replies or timeouts settle before receiving stops.
  public func stop(disconnectTransport: Bool = true, drainExchanges: Bool = false) async {
    if let stopTask {
      await stopTask.value
      if disconnectTransport { await closeTransport() }
      return
    }
    logger.info("Stopping MeshCore session...")
    isRunning = false
    isStopped = true
    if let autoMessageFetchTask { retiredWorkers.append(autoMessageFetchTask) }
    if let autoMessageDrainTask { retiredWorkers.append(autoMessageDrainTask) }
    if let autoContactRefreshTask { retiredWorkers.append(autoContactRefreshTask) }
    if let receiveTask { retiredWorkers.append(receiveTask) }
    stopAutoMessageFetching()
    autoContactRefreshTask?.cancel()
    autoContactRefreshTask = nil
    autoContactRefreshRequested = false
    let worker = Task {
      await finishStopping(drainExchanges: drainExchanges)
    }
    stopTask = worker
    await worker.value
    if disconnectTransport { await closeTransport() }
  }

  private func finishStopping(drainExchanges: Bool) async {
    if drainExchanges {
      await otherParamsSerializer.waitForQuiescence()
      await requestResponseSerializer.waitForQuiescence()
    }
    receiveTask?.cancel()
    receiveTask = nil
    unconsumedLoginDigests.removeAll()
    await meshRequestGate.stop()
    await dispatcher.finishAllSubscriptions()
    updateConnectionState(.disconnected)
    logger.info("MeshCore session stopped")
  }

  private func closeTransport() async {
    if let transportCloseTask {
      await transportCloseTask.value
      return
    }
    let worker = Task { await transport.disconnect() }
    transportCloseTask = worker
    await worker.value
  }

  /// After stop, joins receive workers and exchanges that outlive cancelled callers.
  public func waitForQuiescence() async {
    let workers = retiredWorkers
    for worker in workers {
      await worker.value
    }
    if let inFlightGetMessage { _ = await inFlightGetMessage.result }
    await otherParamsSerializer.waitForQuiescence()
    await requestResponseSerializer.waitForQuiescence()
    retiredWorkers.removeAll()
  }

  // MARK: - Events

  /// Subscribes to all events from the device.
  ///
  /// Each subscriber receives all events independently. Supports bounded buffering of up to 100 events.
  ///
  /// - Returns: An async stream of mesh events that yields ``MeshEvent`` values as they are received.
  public func events() async -> AsyncStream<MeshEvent> {
    await dispatcher.subscribe()
  }

  /// Subscribes to events passing the given filter.
  ///
  /// Prefer this over ``events()`` when the consumer only cares about a
  /// narrow slice of events. The filter is evaluated at dispatch time,
  /// so non-matching events never enter the subscription's 100-slot
  /// bounded buffer (`.bufferingNewest`) — unrelated traffic cannot
  /// evict matching events even if the consumer is slow to drain the stream.
  ///
  /// - Parameter filter: The ``EventFilter`` that determines which events reach the stream.
  /// - Returns: An async stream yielding only events that pass `filter`.
  public func events(filter: EventFilter) async -> AsyncStream<MeshEvent> {
    await dispatcher.subscribe(filter: filter.matches)
  }

  /// Subscribes to all events with an explicit teardown handle.
  ///
  /// Use this when the listener has a bounded lifetime (e.g., a timed scan) and needs the
  /// `for await` loop to exit promptly when the work is done. Pair with ``finishEvents(id:)``.
  ///
  /// - Returns: A tuple of the subscription id (pass to ``finishEvents(id:)``) and the event stream.
  public func eventsTracked() async -> (id: UUID, stream: AsyncStream<MeshEvent>) {
    await dispatcher.subscribeTracked()
  }

  public func eventsTracked(filter: EventFilter) async -> (id: UUID, stream: AsyncStream<MeshEvent>) {
    await dispatcher.subscribeTracked(filter: filter.matches)
  }

  /// Finishes a tracked subscription so its consumer exits after draining buffered events.
  /// Unknown subscription IDs are ignored.
  public func finishEvents(id: UUID) async {
    await dispatcher.finishSubscription(id: id)
  }

  // MARK: - Auto Message Fetching

  /// Starts automatic message fetching.
  ///
  /// When enabled, the session automatically fetches pending messages from the
  /// device whenever it receives a `messagesWaiting` notification.
  ///
  /// - Parameter drainPending: When `true`, queues one immediate drain after
  ///   subscribing so messages already queued on the radio do not strand.
  ///
  /// Call ``stopAutoMessageFetching()`` to disable.
  public func startAutoMessageFetching(drainPending: Bool = false) async {
    guard !isStopped, isRunning else { return }
    if isAutoFetchingMessages {
      if drainPending {
        requestAutoMessageDrain()
      }
      return
    }
    isAutoFetchingMessages = true

    // Subscribe before spawning the loop so a messagesWaiting event
    // dispatched right after this method returns cannot be missed.
    let events = await dispatcher.subscribe(filter: EventFilter.messagesWaiting.matches)
    guard isAutoFetchingMessages, !isStopped else { return }
    autoMessageFetchTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      await autoMessageFetchLoop(events: events)
    }

    if drainPending {
      requestAutoMessageDrain()
    }
  }

  /// Stops automatic message fetching.
  ///
  /// Call this to disable the automatic fetching started by ``startAutoMessageFetching()``.
  public func stopAutoMessageFetching() {
    if let autoMessageFetchTask { retiredWorkers.append(autoMessageFetchTask) }
    if let autoMessageDrainTask { retiredWorkers.append(autoMessageDrainTask) }
    isAutoFetchingMessages = false
    autoMessageDrainRequested = false
    autoMessageFetchTask?.cancel()
    autoMessageFetchTask = nil
    autoMessageDrainTask?.cancel()
    autoMessageDrainTask = nil
  }

  public func suspendMessageFetching() async throws {
    isMessageFetchingSuspended = true
    autoMessageDrainRequested = false
    do {
      _ = try await inFlightGetMessage?.value
    } catch {
      resumeMessageFetching()
      throw error
    }
    await autoMessageDrainTask?.value
  }

  public func resumeMessageFetching() {
    isMessageFetchingSuspended = false
    if isAutoFetchingMessages {
      requestAutoMessageDrain()
    }
  }

  private func autoMessageFetchLoop(events: AsyncStream<MeshEvent>) async {
    for await event in events {
      guard isAutoFetchingMessages else { break }

      if case .messagesWaiting = event {
        requestAutoMessageDrain()
        processedMessagesWaitingCountForTest += 1
      }
    }
  }

  private func requestAutoMessageDrain() {
    guard !isMessageFetchingSuspended else { return }
    autoMessageDrainRequested = true

    guard autoMessageDrainTask == nil else { return }
    autoMessageDrainTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      await runAutoMessageDrainLoop()
    }
  }

  private func runAutoMessageDrainLoop() async {
    defer { autoMessageDrainTask = nil }

    while isAutoFetchingMessages, autoMessageDrainRequested, !Task.isCancelled {
      autoMessageDrainRequested = false

      do {
        while isAutoFetchingMessages, !isMessageFetchingSuspended, !Task.isCancelled {
          let result = try await getMessage()
          if case .noMoreMessages = result { break }
          try await Task.sleep(for: .milliseconds(100))
        }
      } catch {
        logger.debug("Auto message fetch error: \(error.localizedDescription)")
      }
    }
  }

  private func requestAutoContactRefresh() {
    autoContactRefreshRequested = true

    guard autoContactRefreshTask == nil else { return }
    autoContactRefreshTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      await runAutoContactRefreshLoop()
    }
  }

  private func runAutoContactRefreshLoop() async {
    defer { autoContactRefreshTask = nil }

    while autoContactRefreshRequested, !Task.isCancelled {
      autoContactRefreshRequested = false

      do {
        _ = try await ensureContacts(force: true)
      } catch is CancellationError {
        break
      } catch {
        logger.warning("Auto contact refresh failed: \(error.localizedDescription)")
      }
    }
  }

  // MARK: - Receive Path

  /// The background loop for receiving data from the transport.
  private func receiveLoop() async {
    logger.info("Receive loop started")
    for await data in await transport.receivedData {
      await handleReceivedData(data)
    }
    // Stream ended - transport disconnected
    logger.info("Receive loop ended (stream exhausted)")
    // Publish the loss only when the stream ended unexpectedly. During stop() or a
    // failed-start unwind the session has already published its terminal state
    // (.disconnected or .failed); a late .disconnected here would overwrite it.
    guard isRunning else { return }
    await dispatcher.dispatch(.connectionStateChanged(.disconnected))
    updateConnectionState(.disconnected)
    isRunning = false
  }

  /// Handles raw data received from the device.
  ///
  /// Per the MeshCore Companion Radio Protocol, each BLE notification is a complete frame.
  /// No reassembly or buffering is needed - we parse each packet directly.
  private func handleReceivedData(_ data: Data) async {
    guard !data.isEmpty else { return }

    var event = PacketParser.parse(data)

    if case let .parseFailure(_, reason) = event {
      logger.warning("Failed to parse packet: \(data.hexString) - \(reason)")
    } else if case .cliReply = event {
      // Log the event name only. The reply can carry a WiFi password or a BLE PIN.
      logger.debug("Received event: cliReply")
    } else {
      logger.debug("Received event: \(String(describing: event))")
    }

    // Re-parse push status responses with correct layout for room servers
    if case let .statusResponse(response) = event,
       response.layout == .repeater,
       let contact = contactManager.getByKeyPrefix(response.publicKeyPrefix),
       contact.type == .room {
      event = Parsers.StatusResponse.parse(Data(data.dropFirst()), layout: .roomServer)
    }

    trackContactChanges(event: event)
    await logUnacceptedPendingSlotReplyIfIdle(event)
    await dispatcher.dispatch(event)
    if case .channelInfo = event {
      dispatchedChannelInfoCountForTest += 1
    }
  }

  private func logUnacceptedPendingSlotReplyIfIdle(_ event: MeshEvent) async {
    switch event {
    case .binaryResponse, .loginSuccess, .loginFailed, .statusResponse:
      guard await !meshRequestGate.hasActiveHolder else { return }
      let holdActive = await meshRequestGate.hasAnyActiveHold
      gateLogger.debug("Unaccepted \(event.caseName) received with no active exchange (holdActive=\(holdActive))")
    default:
      break
    }
  }

  /// Tracks contact-related changes from received events.
  private func trackContactChanges(event: MeshEvent) {
    // Track contact-related events in ContactManager
    contactManager.trackChanges(from: event)

    // Auto-refresh contacts if enabled and contacts became dirty
    if contactManager.isAutoUpdateEnabled, contactManager.needsRefresh {
      switch event {
      case .advertisement, .pathUpdate, .newContact:
        requestAutoContactRefresh()
      default:
        break
      }
    }

    // Track non-contact state
    switch event {
    case let .currentTime(time):
      cachedTime = time
    case let .selfInfo(info):
      selfInfo = info
    default:
      break
    }
  }

  // MARK: - Test Support

  /// Dispatches an event directly to subscribers, bypassing the transport and parser.
  ///
  /// For tests only — use to verify subscriber behavior without crafting wire bytes.
  func dispatchForTesting(_ event: MeshEvent) async {
    await dispatcher.dispatch(event)
  }

  /// Seeds `selfInfo` for tests so callers that depend on
  /// ``currentSelfInfo`` (e.g. ACK precompute) can run without simulating
  /// an `APP_START` round-trip.
  func installSelfInfoForTest(_ info: SelfInfo) {
    selfInfo = info
  }

  /// Returns the dispatcher's active subscription count. For tests only.
  ///
  /// Integration tests use this to synchronize with a listener task's
  /// subscribe call before dispatching events, avoiding the dispatch-vs-subscribe race.
  var subscriberCountForTest: Int {
    get async { await dispatcher.subscriberCountForTest }
  }

  var autoMessageDrainStateForTest: (requested: Bool, task: Task<Void, Never>?) {
    (autoMessageDrainRequested, autoMessageDrainTask)
  }

  var autoContactRefreshStateForTest: (requested: Bool, task: Task<Void, Never>?) {
    (autoContactRefreshRequested, autoContactRefreshTask)
  }
}

// MARK: - Session Role Conformances

/// The role methods are witnessed by the existing implementations in the
/// `MeshCoreSession+*` extension files; no additional members are needed.
extension MeshCoreSession: ConfigurationSessionOps, AdvertisingSessionOps,
  DiagnosticsSessionOps, RemoteAccessSessionOps {}
