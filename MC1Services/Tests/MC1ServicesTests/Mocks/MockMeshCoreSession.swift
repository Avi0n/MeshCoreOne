import Foundation
import MeshCore

/// Mock implementation of MeshCoreSessionProtocol for testing.
///
/// Configure the mock by setting the stub properties before calling methods.
/// Track method calls by examining the recorded invocations.
///
/// Also conforms to ``AdvertisingSessionOps`` so services such as
/// `AdvertisementService` can be exercised without a second fake session type.
public actor MockMeshCoreSession: MeshCoreSessionProtocol, AdvertisingSessionOps, DiagnosticsSessionOps {
  // MARK: - Connection State

  public var connectionState: AsyncStream<ConnectionState> {
    AsyncStream { continuation in
      continuation.yield(stubbedConnectionState)
      continuation.finish()
    }
  }

  /// Self info to return from currentSelfInfo. Configure via `setCurrentSelfInfo(_:)`.
  public private(set) var currentSelfInfo: SelfInfo?

  // MARK: - Event Streaming

  private struct EventSubscription {
    let filter: EventFilter?
    let continuation: AsyncStream<MeshEvent>.Continuation
  }

  /// Active `events()` subscriptions, keyed so a terminated stream can deregister itself.
  private var eventSubscriptions: [UUID: EventSubscription] = [:]

  public func events() async -> AsyncStream<MeshEvent> {
    makeEventStream(filter: nil).stream
  }

  public func events(filter: EventFilter) async -> AsyncStream<MeshEvent> {
    makeEventStream(filter: filter).stream
  }

  public func eventsTracked(filter: EventFilter) async -> (id: UUID, stream: AsyncStream<MeshEvent>) {
    let tracked = makeEventStream(filter: filter)
    if let event = stubbedWaitForEventResult, filter.matches(event) {
      eventSubscriptions[tracked.id]?.continuation.yield(event)
    }
    return tracked
  }

  public func finishEvents(id: UUID) async {
    eventSubscriptions.removeValue(forKey: id)?.continuation.finish()
  }

  private func makeEventStream(filter: EventFilter?) -> (id: UUID, stream: AsyncStream<MeshEvent>) {
    let id = UUID()
    let (stream, continuation) = AsyncStream<MeshEvent>.makeStream()
    eventSubscriptions[id] = EventSubscription(filter: filter, continuation: continuation)
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      Task { await self.removeEventSubscription(id: id) }
    }
    return (id, stream)
  }

  private func removeEventSubscription(id: UUID) {
    eventSubscriptions[id] = nil
  }

  /// Number of active `events()` subscriptions; lets tests wait until a
  /// consumer has subscribed before yielding events.
  public var eventSubscriptionCount: Int {
    eventSubscriptions.count
  }

  /// Yields an event to every active `events()` subscriber whose filter matches.
  public func yieldEvent(_ event: MeshEvent) {
    for subscription in eventSubscriptions.values where subscription.filter?.matches(event) != false {
      subscription.continuation.yield(event)
    }
  }

  /// Finishes every active `events()` stream, ending subscribers' for-await loops.
  public func finishEventStreams() {
    for subscription in eventSubscriptions.values {
      subscription.continuation.finish()
    }
    eventSubscriptions.removeAll()
  }

  // MARK: - Stubs

  /// The connection state to return from connectionState stream
  public var stubbedConnectionState: ConnectionState = .disconnected

  /// Result to return from sendMessage
  public var stubbedSendMessageResult: Result<MessageSentInfo, Error> = .success(
    MessageSentInfo(route: 0, expectedAck: Data([0x01, 0x02, 0x03, 0x04]), suggestedTimeoutMs: 5000)
  )

  public var stubbedSendMessageWithRetryResult: Result<MessageSentInfo?, Error> = .failure(NotStubbed.method("sendMessageWithRetry"))

  public func setSendMessageWithRetryResult(_ result: Result<MessageSentInfo?, Error>) {
    stubbedSendMessageWithRetryResult = result
  }

  private var sendMessageObserver: (@Sendable () async -> Void)?

  /// Result to return from sendChannelMessage
  public var stubbedSendChannelMessageError: Error?
  public var stubbedSendChannelDataError: Error?
  private var sendChannelDataErrors: [MeshCoreError?] = []

  /// Contacts to return from getContacts
  public var stubbedContacts: [MeshContact] = []

  /// Reported total for `getContactsReportingTotal`. `nil` returns
  /// `stubbedContacts.count` (a complete stream). Set it above the stubbed
  /// count to simulate a truncated stream.
  public var stubbedReportedTotal: Int?

  /// When `true`, `getContactsReportingTotal` returns a `nil` total, simulating a
  /// reply that carried no `contactsStart` header.
  public var stubbedReportsNoTotal = false

  /// Error to throw from getContacts
  public var stubbedGetContactsError: Error?

  /// Contact to return from getContact (by public key) when no per-key stub is set.
  public var stubbedContact: MeshContact?

  /// Error to throw from getContact when no per-key error is set.
  public var stubbedGetContactError: Error?

  /// Per-key contact results for `getContact`. Takes precedence over `stubbedContact`.
  public var stubbedContactsByKey: [Data: MeshContact?] = [:]

  /// Per-key errors for `getContact`. Takes precedence over `stubbedGetContactError`.
  public var stubbedGetContactErrorsByKey: [Data: Error] = [:]

  /// Per-key hold gates: when present, `getContact` suspends until the continuation is resumed.
  private var getContactHoldContinuations: [Data: CheckedContinuation<Void, Never>] = [:]
  private var getContactHoldRequested: Set<Data> = []

  /// When true, the next `getContacts` parks until `releaseGetContacts()`.
  private var getContactsHoldRequested = false
  private var getContactsHoldActive = false
  private var getContactsHoldContinuation: CheckedContinuation<Void, Never>?
  private var getContactsStartWaiters: [CheckedContinuation<Void, Never>] = []

  /// Error to throw from addContact
  public var stubbedAddContactError: Error?

  /// Error to throw from removeContact
  public var stubbedRemoveContactError: Error?

  /// Error to throw from resetPath
  public var stubbedResetPathError: Error?
  /// When true, `resetPath` clears the seeded radio contact to flood before throwing `stubbedResetPathError`.
  public var stubbedResetPathWritesFloodBeforeError = false

  public func setStubbedResetPathWritesFloodBeforeError(_ value: Bool) {
    stubbedResetPathWritesFloodBeforeError = value
  }

  public var stubbedDiscoverPathResults: [Result<PathInfo, Error>] = []

  public func setStubbedDiscoverPathResults(_ results: [Result<PathInfo, Error>]) {
    stubbedDiscoverPathResults = results
  }

  /// Result to return from sendPathDiscovery
  public var stubbedSendPathDiscoveryResult: Result<MessageSentInfo, Error> = .success(
    MessageSentInfo(route: 0, expectedAck: Data([0x01, 0x02, 0x03, 0x04]), suggestedTimeoutMs: 5000)
  )

  /// Channel info to return from getChannel, keyed by index
  public var stubbedChannels: [UInt8: ChannelInfo] = [:]
  private var stubbedGetChannelResults: [Result<ChannelInfo, Error>] = []

  public func setStubbedChannels(_ channels: [UInt8: ChannelInfo]) {
    stubbedChannels = channels
  }

  /// Error to throw from getChannel
  public var stubbedGetChannelError: Error?

  /// Per-index getChannel failures. These indices are reported missing by `getChannels`
  /// so the reconcile path calls `getChannel` and records the error.
  public var stubbedGetChannelErrorsByIndex: [UInt8: Error] = [:]

  /// Error to throw from setChannel
  public var stubbedSetChannelError: Error?

  public func setGetChannelError(_ error: Error?, at index: UInt8) {
    stubbedGetChannelErrorsByIndex[index] = error
  }

  public func setSetChannelError(_ error: Error?) {
    stubbedSetChannelError = error
  }

  private var getChannelHoldIndices: Set<UInt8> = []
  private var getChannelHoldActive = false
  private var heldGetChannelIndex: UInt8?
  private var getChannelHoldContinuation: CheckedContinuation<Void, Never>?
  private var getChannelHoldWaiters: [CheckedContinuation<UInt8, Never>] = []

  private var getChannelsHoldRequested = false
  private var getChannelsHoldActive = false
  private var getChannelsHoldContinuation: CheckedContinuation<Void, Never>?
  private var getChannelsStartWaiters: [CheckedContinuation<Void, Never>] = []

  private var setChannelHoldRequested = false
  private var setChannelHoldActive = false
  private var setChannelHoldContinuation: CheckedContinuation<Void, Never>?
  private var setChannelStartWaiters: [CheckedContinuation<Void, Never>] = []

  /// Event to return from waitForEvent (nil simulates a timeout)
  public var stubbedWaitForEventResult: MeshEvent?

  /// When set, `changeContactFlags` awaits this before returning. A throw fails the call.
  public var changeContactFlagsHold: (@Sendable () async throws -> Void)?

  /// When set, `removeContact` awaits this before deleting. A throw fails the call.
  public var removeContactHold: (@Sendable () async throws -> Void)?

  /// Radio contacts updated by flag, path, add, and remove calls. `getContact` returns
  /// these ahead of one-shot stubs so a later command sees the committed radio record.
  public private(set) var radioContacts: [Data: MeshContact] = [:]

  public func seedRadioContact(_ contact: MeshContact) {
    radioContacts[contact.publicKey] = contact
  }

  public func setRemoveContactHold(_ hold: (@Sendable () async throws -> Void)?) {
    removeContactHold = hold
  }

  /// Result to return from getMessage
  public var stubbedGetMessageResult: Result<MessageResult, Error> = .success(.noMoreMessages)
  private var queuedMessageResults: [MessageResult] = []

  public func setGetMessageResult(_ result: Result<MessageResult, Error>) {
    stubbedGetMessageResult = result
  }

  func setQueuedMessageResults(_ results: [MessageResult]) {
    queuedMessageResults = results
  }

  /// Results to return from successive `login` calls, consumed FIFO.
  public var stubbedLoginResults: [Result<LoginExchangeResult, Error>] = []

  public func setStubbedLoginResults(_ results: [Result<LoginExchangeResult, Error>]) {
    stubbedLoginResults = results
  }

  /// Results to return from successive `sendLogin` calls, consumed FIFO.
  public var stubbedSendLoginResults: [Result<MessageSentInfo, Error>] = []
  private var sendLoginHold: (@Sendable () async throws -> Void)?

  /// Result to return from `sendCommand`. The short suggested timeout keeps
  /// CLI polling loops in tests brief.
  public var stubbedSendCommandResult: Result<MessageSentInfo, Error> = .success(
    MessageSentInfo(route: 0, expectedAck: Data(), suggestedTimeoutMs: 100)
  )
  private var sendCommandHold: (@Sendable () async throws -> Void)?

  public func setSendCommandResult(_ result: Result<MessageSentInfo, Error>) {
    stubbedSendCommandResult = result
  }

  public func setSendCommandHold(_ hold: (@Sendable () async throws -> Void)?) {
    sendCommandHold = hold
  }

  /// Result to return from `requestStatus` when the FIFO list is empty.
  public var stubbedRequestStatusResult: Result<StatusResponse, Error> =
    .failure(NotStubbed.method("requestStatus"))

  /// Results consumed FIFO by successive `requestStatus` calls. When non-empty,
  /// takes precedence over `stubbedRequestStatusResult`.
  public var stubbedRequestStatusResults: [Result<StatusResponse, Error>] = []

  /// Result to return from `requestTelemetry` when the FIFO list is empty.
  public var stubbedRequestTelemetryResult: Result<TelemetryResponse, Error> =
    .failure(NotStubbed.method("requestTelemetry"))

  /// Results consumed FIFO by successive `requestTelemetry` calls.
  public var stubbedRequestTelemetryResults: [Result<TelemetryResponse, Error>] = []

  /// Result to return from `requestOwnerInfo`.
  public var stubbedRequestOwnerInfoResult: Result<OwnerInfoResponse, Error> =
    .failure(NotStubbed.method("requestOwnerInfo"))

  /// Results consumed FIFO by successive `requestOwnerInfo` calls.
  public var stubbedRequestOwnerInfoResults: [Result<OwnerInfoResponse, Error>] = []

  // MARK: - Recorded Invocations

  public struct SendMessageInvocation: Sendable, Equatable {
    public let destination: Data
    public let text: String
    public let timestamp: Date
    public let attempt: UInt8
  }

  public struct SendChannelMessageInvocation: Sendable, Equatable {
    public let channel: UInt8
    public let text: String
    public let timestamp: Date
  }

  public struct SendChannelDataInvocation: Sendable, Equatable {
    public let channelIndex: UInt8
    public let dataType: UInt16
    public let payload: Data
    /// Nil when the send omitted the flood-scope preface.
    public let floodScope: ResolvedFloodScope?
  }

  public struct AddContactInvocation: Sendable, Equatable {
    public let contact: MeshContact
  }

  public struct SendLoginInvocation: Sendable, Equatable {
    public let destination: Data
    public let password: String
  }

  public struct LoginInvocation: Sendable, Equatable {
    public let destination: Data
    public let password: String
    public let priority: MeshRequestPriority
    public let samePasswordExemption: Bool
  }

  public struct DiscoverPathInvocation: Sendable, Equatable {
    public let destination: Data
    public let priority: MeshRequestPriority
  }

  public struct SendCommandInvocation: Sendable, Equatable {
    public let destination: Data
    public let command: String
    public let textType: TextType
  }

  public struct SetChannelInvocation: Sendable, Equatable {
    public let index: UInt8
    public let name: String
    public let secret: Data
  }

  public struct WaitForEventInvocation: Sendable {
    public let filter: EventFilter
    public let timeout: TimeInterval?
  }

  public struct SendMessageWithRetryInvocation: Sendable, Equatable {
    public let destination: Data
    public let text: String
    public let timestamp: Date
    public let maxAttempts: Int
    public let floodAfter: Int
    public let maxFloodAttempts: Int
    public let timeout: TimeInterval?
  }

  public private(set) var sendMessageInvocations: [SendMessageInvocation] = []
  public private(set) var sendMessageWithRetryInvocations: [SendMessageWithRetryInvocation] = []
  public private(set) var sendChannelMessageInvocations: [SendChannelMessageInvocation] = []
  public private(set) var sendChannelDataInvocations: [SendChannelDataInvocation] = []
  public private(set) var getContactsInvocations: [Date?] = []
  public private(set) var getContactPublicKeys: [Data] = []
  public private(set) var addContactInvocations: [AddContactInvocation] = []
  public private(set) var sendLoginInvocations: [SendLoginInvocation] = []
  public private(set) var loginInvocations: [LoginInvocation] = []
  public private(set) var completedSendLoginCount = 0
  public private(set) var sendCommandInvocations: [SendCommandInvocation] = []
  public private(set) var removeContactPublicKeys: [Data] = []
  public private(set) var resetPathPublicKeys: [Data] = []
  public private(set) var sendPathDiscoveryDestinations: [Data] = []
  public private(set) var discoverPathInvocations: [DiscoverPathInvocation] = []
  public private(set) var requestStatusPriorities: [MeshRequestPriority] = []
  public private(set) var requestTelemetryPriorities: [MeshRequestPriority] = []
  public private(set) var requestOwnerInfoPriorities: [MeshRequestPriority] = []
  public private(set) var getChannelIndices: [UInt8] = []
  public private(set) var setChannelInvocations: [SetChannelInvocation] = []
  public private(set) var waitForEventInvocations: [WaitForEventInvocation] = []
  public private(set) var getMessageTimeouts: [TimeInterval?] = []
  public private(set) var startAutoMessageFetchingCallCount = 0
  public private(set) var startAutoMessageFetchingDrainPendingArguments: [Bool] = []
  public private(set) var stopAutoMessageFetchingCallCount = 0

  // MARK: - Initialization

  public init() {}

  // MARK: - Test Configuration

  /// Sets the contacts returned by `getContacts(since:)`. Actor isolation forbids writing the
  /// stub property directly from a test, so configuration goes through this isolated setter.
  public func setStubbedContacts(_ contacts: [MeshContact]) {
    stubbedContacts = contacts
  }

  /// Actor isolation forbids writing `changeContactFlagsHold` from a test.
  public func setChangeContactFlagsHold(_ hold: (@Sendable () async throws -> Void)?) {
    changeContactFlagsHold = hold
  }

  /// Sets the reported total for `getContactsReportingTotal` (isolated setter).
  /// Set it above the stubbed contact count to simulate a truncated stream.
  public func setStubbedReportedTotal(_ total: Int?) {
    stubbedReportedTotal = total
  }

  /// Makes `getContactsReportingTotal` return a `nil` total (no `contactsStart`
  /// header), through an isolated setter.
  public func setStubbedReportsNoTotal(_ reportsNoTotal: Bool) {
    stubbedReportsNoTotal = reportsNoTotal
  }

  /// Sets the error `getContactsReportingTotal` throws after its hold releases.
  public func setGetContactsError(_ error: Error?) {
    stubbedGetContactsError = error
  }

  /// Sets the self info returned by `currentSelfInfo`, through an isolated setter
  /// for the same actor-isolation reason as `setStubbedContacts`.
  public func setCurrentSelfInfo(_ selfInfo: SelfInfo?) {
    currentSelfInfo = selfInfo
  }

  public func setSendMessageResult(_ result: Result<MessageSentInfo, Error>) {
    stubbedSendMessageResult = result
  }

  public func setSendMessageObserver(_ observer: (@Sendable () async -> Void)?) {
    sendMessageObserver = observer
  }

  public func setWaitForEventResult(_ event: MeshEvent?) {
    stubbedWaitForEventResult = event
  }

  public func setSendChannelMessageError(_ error: Error?) {
    stubbedSendChannelMessageError = error
  }

  public func setSendChannelDataError(_ error: Error?) {
    stubbedSendChannelDataError = error
  }

  public func setSendChannelDataErrors(_ errors: [MeshCoreError?]) {
    sendChannelDataErrors = errors
  }

  public func setGetChannelError(_ error: Error?) {
    stubbedGetChannelError = error
  }

  public func setGetChannelResults(_ results: [Result<ChannelInfo, Error>]) {
    stubbedGetChannelResults = results
  }

  /// Sets the results returned by successive `sendLogin` calls (isolated setter).
  public func setSendLoginResults(_ results: [Result<MessageSentInfo, Error>]) {
    stubbedSendLoginResults = results
  }

  public func setSendLoginHold(_ hold: (@Sendable () async throws -> Void)?) {
    sendLoginHold = hold
  }

  /// Sets the result returned by `requestStatus` (isolated setter).
  public func setRequestStatusResult(_ result: Result<StatusResponse, Error>) {
    stubbedRequestStatusResult = result
    stubbedRequestStatusResults = []
  }

  /// Sets FIFO results for successive `requestStatus` calls (isolated setter).
  public func setRequestStatusResults(_ results: [Result<StatusResponse, Error>]) {
    stubbedRequestStatusResults = results
  }

  /// Sets FIFO results for successive `requestTelemetry` calls (isolated setter).
  public func setRequestTelemetryResults(_ results: [Result<TelemetryResponse, Error>]) {
    stubbedRequestTelemetryResults = results
  }

  /// Sets FIFO results for successive `requestOwnerInfo` calls (isolated setter).
  public func setRequestOwnerInfoResults(_ results: [Result<OwnerInfoResponse, Error>]) {
    stubbedRequestOwnerInfoResults = results
  }

  /// Sets the error thrown by `addContact` (isolated setter).
  public func setAddContactError(_ error: Error?) {
    stubbedAddContactError = error
  }

  /// Sets the contact returned by `getContact` for a specific public key.
  public func setStubbedResetPathError(_ error: Error?) {
    stubbedResetPathError = error
  }

  public func setStubbedContact(_ contact: MeshContact?, for publicKey: Data) {
    stubbedContactsByKey[publicKey] = contact
  }

  /// Sets the error thrown by `getContact` for a specific public key.
  public func setGetContactError(_ error: Error?, for publicKey: Data) {
    if let error {
      stubbedGetContactErrorsByKey[publicKey] = error
    } else {
      stubbedGetContactErrorsByKey.removeValue(forKey: publicKey)
    }
  }

  /// Causes the next `getContact` for `publicKey` to suspend until `releaseGetContact(for:)` is called.
  public func holdNextGetContact(for publicKey: Data) {
    getContactHoldRequested.insert(publicKey)
  }

  /// Releases a held `getContact` for `publicKey`.
  /// Does not clear a pending `holdNextGetContact` for a *future* call on the same key.
  public func releaseGetContact(for publicKey: Data) {
    if let continuation = getContactHoldContinuations.removeValue(forKey: publicKey) {
      continuation.resume()
    }
  }

  /// Whether a `getContact` for `publicKey` is currently suspended on a hold gate.
  public func isGetContactHeld(for publicKey: Data) -> Bool {
    getContactHoldContinuations[publicKey] != nil
  }

  /// Causes the next `getContacts` to suspend until `releaseGetContacts()` is called.
  public func holdNextGetContacts() {
    getContactsHoldRequested = true
  }

  /// Suspends until a held `getContacts` has entered its gate (claim + body in progress).
  public func waitForGetContactsStart() async {
    if getContactsHoldActive { return }
    await withCheckedContinuation { getContactsStartWaiters.append($0) }
  }

  /// Releases a held `getContacts` call.
  public func releaseGetContacts() {
    getContactsHoldContinuation?.resume()
    getContactsHoldContinuation = nil
  }

  /// Whether a `getContacts` call is currently suspended on the hold gate.
  public func isGetContactsHeld() -> Bool {
    getContactsHoldContinuation != nil
  }

  /// Parks the next `getChannel` for `index` after it has snapshotted the current stub.
  public func holdGetChannel(at index: UInt8) {
    getChannelHoldIndices.insert(index)
  }

  /// Suspends until a held `getChannel` has snapshotted its stub and parked.
  public func waitForHeldGetChannel() async -> UInt8 {
    if getChannelHoldActive, let index = heldGetChannelIndex {
      return index
    }
    return await withCheckedContinuation { getChannelHoldWaiters.append($0) }
  }

  /// Releases a held `getChannel` for `index` and disarms that index.
  public func releaseGetChannel(at index: UInt8) {
    getChannelHoldIndices.remove(index)
    getChannelHoldContinuation?.resume()
    getChannelHoldContinuation = nil
  }

  /// Parks the next `getChannels` after it has snapshotted every requested stub.
  public func holdNextGetChannels() {
    getChannelsHoldRequested = true
  }

  /// Suspends until a held `getChannels` has snapshotted its stubs and parked.
  public func waitForGetChannelsHold() async {
    if getChannelsHoldActive { return }
    await withCheckedContinuation { getChannelsStartWaiters.append($0) }
  }

  /// Releases a held `getChannels` call.
  public func releaseGetChannels() {
    getChannelsHoldContinuation?.resume()
    getChannelsHoldContinuation = nil
  }

  /// Parks the next `setChannel` after the invocation is recorded and before the stub changes.
  public func holdNextSetChannel() {
    setChannelHoldRequested = true
  }

  /// Suspends until a held `setChannel` has recorded its invocation and parked.
  public func waitForSetChannelHold() async {
    if setChannelHoldActive { return }
    await withCheckedContinuation { setChannelStartWaiters.append($0) }
  }

  /// Releases a held `setChannel` call.
  public func releaseSetChannelHold() {
    setChannelHoldContinuation?.resume()
    setChannelHoldContinuation = nil
  }

  // MARK: - Protocol Methods

  public func sendMessage(to destination: Data, text: String, timestamp: Date, attempt: UInt8) async throws -> MessageSentInfo {
    sendMessageInvocations.append(SendMessageInvocation(destination: destination, text: text, timestamp: timestamp, attempt: attempt))
    await sendMessageObserver?()
    switch stubbedSendMessageResult {
    case let .success(info):
      return info
    case let .failure(error):
      throw error
    }
  }

  public func sendChannelMessage(channel: UInt8, text: String, timestamp: Date) async throws {
    sendChannelMessageInvocations.append(SendChannelMessageInvocation(channel: channel, text: text, timestamp: timestamp))
    if let error = stubbedSendChannelMessageError {
      throw error
    }
  }

  public func sendChannelMessage(
    channel: UInt8,
    text: String,
    timestamp: Date,
    floodScope: ResolvedFloodScope
  ) async throws {
    try await sendChannelMessage(channel: channel, text: text, timestamp: timestamp)
  }

  public func sendChannelData(
    channelIndex: UInt8, dataType: UInt16, payload: Data, floodScope: ResolvedFloodScope
  ) async throws {
    try await recordChannelData(
      channelIndex: channelIndex, dataType: dataType, payload: payload, floodScope: floodScope
    )
  }

  public func sendChannelData(
    channelIndex: UInt8,
    dataType: UInt16,
    payload: Data,
    pathLength _: UInt8,
    pathBytes _: Data
  ) async throws {
    try await recordChannelData(
      channelIndex: channelIndex, dataType: dataType, payload: payload, floodScope: nil
    )
  }

  private func recordChannelData(
    channelIndex: UInt8,
    dataType: UInt16,
    payload: Data,
    floodScope: ResolvedFloodScope?
  ) async throws {
    sendChannelDataInvocations.append(SendChannelDataInvocation(
      channelIndex: channelIndex, dataType: dataType, payload: payload, floodScope: floodScope
    ))
    if !sendChannelDataErrors.isEmpty {
      if let error = sendChannelDataErrors.removeFirst() { throw error }
      return
    }
    if let error = stubbedSendChannelDataError { throw error }
  }

  public func getContacts(since lastModified: Date?) async throws -> [MeshContact] {
    try await getContactsReportingTotal(since: lastModified).contacts
  }

  public func getContactsReportingTotal(since lastModified: Date?) async throws -> ContactFetchResult {
    getContactsInvocations.append(lastModified)
    if getContactsHoldRequested {
      getContactsHoldRequested = false
      getContactsHoldActive = true
      while !getContactsStartWaiters.isEmpty {
        getContactsStartWaiters.removeFirst().resume()
      }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        getContactsHoldContinuation = continuation
      }
      getContactsHoldActive = false
    }
    if let error = stubbedGetContactsError {
      throw error
    }
    return ContactFetchResult(
      contacts: stubbedContacts,
      reportedTotal: stubbedReportsNoTotal ? nil : (stubbedReportedTotal ?? stubbedContacts.count)
    )
  }

  public func getContact(publicKey: Data) async throws -> MeshContact? {
    getContactPublicKeys.append(publicKey)

    if getContactHoldRequested.contains(publicKey) {
      getContactHoldRequested.remove(publicKey)
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        getContactHoldContinuations[publicKey] = continuation
      }
    }

    if let error = stubbedGetContactErrorsByKey[publicKey] {
      throw error
    }
    if let error = stubbedGetContactError {
      throw error
    }
    if let seeded = radioContacts[publicKey] {
      return seeded
    }
    if let keyed = stubbedContactsByKey[publicKey] {
      return keyed
    }
    return stubbedContact
  }

  // MARK: - AdvertisingSessionOps

  public func sendAdvertisement(flood: Bool) async throws {}

  public func setName(_ name: String) async throws {}

  public func setCoordinates(latitude: Double, longitude: Double) async throws {}

  public func failNextAddContact(_ error: Error) {
    stubbedAddContactError = error
  }

  public func addContact(_ contact: MeshContact) async throws {
    addContactInvocations.append(AddContactInvocation(contact: contact))
    if let error = stubbedAddContactError {
      throw error
    }
    if radioContacts[contact.publicKey] != nil {
      radioContacts[contact.publicKey] = contact
    }
  }

  public func removeContact(publicKey: Data) async throws {
    removeContactPublicKeys.append(publicKey)
    try await removeContactHold?()
    if let error = stubbedRemoveContactError {
      throw error
    }
    radioContacts.removeValue(forKey: publicKey)
  }

  public func resetPath(publicKey: Data) async throws {
    resetPathPublicKeys.append(publicKey)
    if let error = stubbedResetPathError {
      if stubbedResetPathWritesFloodBeforeError, let existing = radioContacts[publicKey] {
        radioContacts[publicKey] = MeshContact(
          id: existing.id,
          publicKey: existing.publicKey,
          type: existing.type,
          typeRawValue: existing.typeRawValue,
          flags: existing.flags,
          outPathLength: PacketBuilder.floodPathSentinel,
          outPath: Data(),
          advertisedName: existing.advertisedName,
          lastAdvertisement: existing.lastAdvertisement,
          latitude: existing.latitude,
          longitude: existing.longitude,
          lastModified: existing.lastModified
        )
      }
      throw error
    }
    if let existing = radioContacts[publicKey] {
      radioContacts[publicKey] = MeshContact(
        id: existing.id,
        publicKey: existing.publicKey,
        type: existing.type,
        typeRawValue: existing.typeRawValue,
        flags: existing.flags,
        outPathLength: PacketBuilder.floodPathSentinel,
        outPath: Data(),
        advertisedName: existing.advertisedName,
        lastAdvertisement: existing.lastAdvertisement,
        latitude: existing.latitude,
        longitude: existing.longitude,
        lastModified: existing.lastModified
      )
    }
  }

  public func discoverPath(
    to destination: Data,
    priority: MeshRequestPriority,
    budget: @escaping @Sendable (MessageSentInfo) -> TimeInterval,
    onTimeoutKnown: (@Sendable (TimeInterval) async -> Void)?
  ) async throws -> PathInfo {
    sendPathDiscoveryDestinations.append(destination)
    discoverPathInvocations.append(DiscoverPathInvocation(destination: destination, priority: priority))
    if !stubbedDiscoverPathResults.isEmpty {
      let result = stubbedDiscoverPathResults.removeFirst()
      switch result {
      case let .success(pathInfo):
        return pathInfo
      case let .failure(error):
        throw error
      }
    }
    switch stubbedSendPathDiscoveryResult {
    case let .success(info):
      await onTimeoutKnown?(budget(info))
      throw MeshCoreError.timeout
    case let .failure(error):
      throw error
    }
  }

  public func getChannel(index: UInt8) async throws -> ChannelInfo {
    getChannelIndices.append(index)
    if !stubbedGetChannelResults.isEmpty {
      return try stubbedGetChannelResults.removeFirst().get()
    }
    if let error = stubbedGetChannelErrorsByIndex[index] ?? stubbedGetChannelError {
      throw error
    }
    let snapshot = stubbedChannels[index] ?? ChannelInfo(index: index, name: "", secret: Data(repeating: 0, count: 16))
    if getChannelHoldIndices.contains(index) {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        getChannelHoldContinuation = continuation
        heldGetChannelIndex = index
        getChannelHoldActive = true
        while !getChannelHoldWaiters.isEmpty {
          getChannelHoldWaiters.removeFirst().resume(returning: index)
        }
      }
      getChannelHoldActive = false
      heldGetChannelIndex = nil
    }
    return snapshot
  }

  public func getChannels(indices: [UInt8]) async throws -> (received: [ChannelInfo], missing: [UInt8]) {
    getChannelIndices.append(contentsOf: indices)
    if let error = stubbedGetChannelError {
      throw error
    }
    var received: [ChannelInfo] = []
    var missing: [UInt8] = []
    for index in indices {
      if stubbedGetChannelErrorsByIndex[index] != nil {
        missing.append(index)
      } else {
        received.append(
          stubbedChannels[index] ?? ChannelInfo(index: index, name: "", secret: Data(repeating: 0, count: 16))
        )
      }
    }
    if getChannelsHoldRequested {
      getChannelsHoldRequested = false
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        getChannelsHoldContinuation = continuation
        getChannelsHoldActive = true
        while !getChannelsStartWaiters.isEmpty {
          getChannelsStartWaiters.removeFirst().resume()
        }
      }
      getChannelsHoldActive = false
    }
    return (received: received, missing: missing)
  }

  public func setChannel(index: UInt8, name: String, secret: Data) async throws {
    setChannelInvocations.append(SetChannelInvocation(index: index, name: name, secret: secret))
    if setChannelHoldRequested {
      setChannelHoldRequested = false
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        setChannelHoldContinuation = continuation
        setChannelHoldActive = true
        while !setChannelStartWaiters.isEmpty {
          setChannelStartWaiters.removeFirst().resume()
        }
      }
      setChannelHoldActive = false
    }
    if let error = stubbedSetChannelError {
      throw error
    }
    stubbedChannels[index] = ChannelInfo(index: index, name: name, secret: secret)
  }

  public func shareContact(publicKey: Data) async throws {
    // Stub - not used in current tests
  }

  public func exportContact(publicKey: Data?) async throws -> String {
    // Stub - not used in current tests
    ""
  }

  public func importContact(cardData: Data) async throws {
    // Stub - not used in current tests
  }

  public private(set) var changeContactFlagsCalls: [(contact: MeshContact, flags: ContactFlags)] = []

  public func changeContactFlags(_ contact: MeshContact, flags: ContactFlags) async throws {
    changeContactFlagsCalls.append((contact, flags))
    try await changeContactFlagsHold?()
    guard radioContacts[contact.publicKey] != nil else { return }
    radioContacts[contact.publicKey] = MeshContact(
      id: contact.id,
      publicKey: contact.publicKey,
      type: contact.type,
      typeRawValue: contact.typeRawValue,
      flags: flags,
      outPathLength: contact.outPathLength,
      outPath: contact.outPath,
      advertisedName: contact.advertisedName,
      lastAdvertisement: contact.lastAdvertisement,
      latitude: contact.latitude,
      longitude: contact.longitude,
      lastModified: contact.lastModified
    )
  }

  public func waitForEvent(filter: EventFilter, timeout: TimeInterval?) async -> MeshEvent? {
    waitForEventInvocations.append(WaitForEventInvocation(filter: filter, timeout: timeout))
    return stubbedWaitForEventResult
  }

  public func getMessage(timeout: TimeInterval?) async throws -> MessageResult {
    getMessageTimeouts.append(timeout)
    if !queuedMessageResults.isEmpty { return queuedMessageResults.removeFirst() }
    switch stubbedGetMessageResult {
    case let .success(result):
      return result
    case let .failure(error):
      throw error
    }
  }

  public func startAutoMessageFetching(drainPending: Bool = false) async {
    startAutoMessageFetchingCallCount += 1
    startAutoMessageFetchingDrainPendingArguments.append(drainPending)
  }

  public func suspendMessageFetching() async throws {}

  public func resumeMessageFetching() {}

  public func stopAutoMessageFetching() {
    stopAutoMessageFetchingCallCount += 1
  }

  // MARK: - Test Helpers

  /// Error thrown by remote-access methods that a given test has not configured.
  enum NotStubbed: Error { case method(String) }

  /// Resets all recorded invocations
  public func reset() {
    sendMessageInvocations = []
    sendMessageWithRetryInvocations = []
    sendChannelMessageInvocations = []
    sendChannelDataInvocations = []
    getContactsInvocations = []
    getContactPublicKeys = []
    addContactInvocations = []
    sendLoginInvocations = []
    loginInvocations = []
    completedSendLoginCount = 0
    sendCommandInvocations = []
    removeContactPublicKeys = []
    resetPathPublicKeys = []
    sendPathDiscoveryDestinations = []
    discoverPathInvocations = []
    requestStatusPriorities = []
    requestTelemetryPriorities = []
    requestOwnerInfoPriorities = []
    getChannelIndices = []
    setChannelInvocations = []
    waitForEventInvocations = []
    getMessageTimeouts = []
    startAutoMessageFetchingCallCount = 0
    startAutoMessageFetchingDrainPendingArguments = []
    stopAutoMessageFetchingCallCount = 0
  }
}

// MARK: - RemoteAccessSessionOps

extension MockMeshCoreSession: RemoteAccessSessionOps {
  public func login(
    to destination: Data,
    password: String,
    priority: MeshRequestPriority,
    budget: @escaping @Sendable (MessageSentInfo) -> TimeInterval,
    onTimeoutKnown: (@Sendable (TimeInterval) async -> Void)?,
    samePasswordExemption: Bool
  ) async throws -> LoginExchangeResult {
    sendLoginInvocations.append(SendLoginInvocation(destination: destination, password: password))
    loginInvocations.append(LoginInvocation(
      destination: destination,
      password: password,
      priority: priority,
      samePasswordExemption: samePasswordExemption
    ))
    defer { completedSendLoginCount += 1 }
    try await sendLoginHold?()
    if !stubbedLoginResults.isEmpty {
      let result = stubbedLoginResults.removeFirst()
      switch result {
      case let .success(outcome):
        return outcome
      case let .failure(error):
        throw error
      }
    }
    guard !stubbedSendLoginResults.isEmpty else { throw NotStubbed.method("login") }
    let sentResult = stubbedSendLoginResults.removeFirst()
    switch sentResult {
    case let .success(info):
      await onTimeoutKnown?(budget(info))
      throw MeshCoreError.timeout
    case let .failure(error):
      throw error
    }
  }

  public func sendLogout(to destination: Data) async throws {}

  public func sendCommand(
    to destination: Data,
    command: String,
    textType: TextType,
    timestamp: Date
  ) async throws -> MessageSentInfo {
    sendCommandInvocations.append(
      SendCommandInvocation(destination: destination, command: command, textType: textType)
    )
    let result = stubbedSendCommandResult
    try await sendCommandHold?()
    switch result {
    case let .success(info): return info
    case let .failure(error): throw error
    }
  }

  public func sendKeepAlive(
    to publicKey: Data,
    syncSince: @escaping @Sendable () async throws -> UInt32,
    beforeSend: @escaping @Sendable () throws -> Void
  ) async throws -> MessageSentInfo {
    throw NotStubbed.method("sendKeepAlive")
  }

  public func requestOwnerInfo(from publicKey: Data, priority: MeshRequestPriority) async throws -> OwnerInfoResponse {
    try await requestOwnerInfo(from: publicKey, priority: priority, onTimeoutKnown: nil)
  }

  public func requestOwnerInfo(
    from publicKey: Data,
    priority: MeshRequestPriority,
    onTimeoutKnown: (@Sendable (TimeInterval) async -> Void)?
  ) async throws -> OwnerInfoResponse {
    requestOwnerInfoPriorities.append(priority)
    if !stubbedRequestOwnerInfoResults.isEmpty {
      switch stubbedRequestOwnerInfoResults.removeFirst() {
      case let .success(response): return response
      case let .failure(error): throw error
      }
    }
    switch stubbedRequestOwnerInfoResult {
    case let .success(response): return response
    case let .failure(error): throw error
    }
  }

  public func requestStatus(from publicKey: Data, priority: MeshRequestPriority) async throws -> StatusResponse {
    try await requestStatus(from: publicKey, type: .repeater, priority: priority)
  }

  public func requestStatus(from publicKey: Data, type: ContactType, priority: MeshRequestPriority) async throws -> StatusResponse {
    try await requestStatus(from: publicKey, type: type, priority: priority, onTimeoutKnown: nil)
  }

  public func requestStatus(
    from publicKey: Data,
    type: ContactType,
    priority: MeshRequestPriority,
    onTimeoutKnown: (@Sendable (TimeInterval) async -> Void)?
  ) async throws -> StatusResponse {
    requestStatusPriorities.append(priority)
    if !stubbedRequestStatusResults.isEmpty {
      switch stubbedRequestStatusResults.removeFirst() {
      case let .success(response): return response
      case let .failure(error): throw error
      }
    }
    switch stubbedRequestStatusResult {
    case let .success(response): return response
    case let .failure(error): throw error
    }
  }

  public func requestTelemetry(from publicKey: Data, priority: MeshRequestPriority) async throws -> TelemetryResponse {
    try await requestTelemetry(from: publicKey, priority: priority, onTimeoutKnown: nil)
  }

  public func requestTelemetry(
    from publicKey: Data,
    priority: MeshRequestPriority,
    onTimeoutKnown: (@Sendable (TimeInterval) async -> Void)?
  ) async throws -> TelemetryResponse {
    requestTelemetryPriorities.append(priority)
    if !stubbedRequestTelemetryResults.isEmpty {
      switch stubbedRequestTelemetryResults.removeFirst() {
      case let .success(response): return response
      case let .failure(error): throw error
      }
    }
    switch stubbedRequestTelemetryResult {
    case let .success(response): return response
    case let .failure(error): throw error
    }
  }

  public func fetchAllNeighbours(
    from publicKey: Data,
    orderBy: UInt8,
    pubkeyPrefixLength: UInt8,
    priority: MeshRequestPriority
  ) async throws -> NeighboursResponse {
    throw NotStubbed.method("fetchAllNeighbours")
  }

  public func requestMMA(
    from publicKey: Data,
    start: Date,
    end: Date,
    priority: MeshRequestPriority
  ) async throws -> MMAResponse {
    throw NotStubbed.method("requestMMA")
  }

  public func requestACL(from publicKey: Data, priority: MeshRequestPriority) async throws -> ACLResponse {
    throw NotStubbed.method("requestACL")
  }

  public func getSelfTelemetry() async throws -> TelemetryResponse {
    throw NotStubbed.method("getSelfTelemetry")
  }

  public func sendTrace(
    tag: UInt32?,
    authCode: UInt32?,
    flags: UInt8,
    path: Data?
  ) async throws -> MessageSentInfo {
    throw NotStubbed.method("sendTrace")
  }

  public func requestNeighbours(
    from publicKey: Data,
    count: UInt8,
    offset: UInt16,
    orderBy: UInt8,
    pubkeyPrefixLength: UInt8,
    priority: MeshRequestPriority
  ) async throws -> NeighboursResponse {
    throw NotStubbed.method("requestNeighbours")
  }

  public func sendMessageWithRetry(
    to destination: Data,
    text: String,
    timestamp: Date,
    maxAttempts: Int,
    floodAfter: Int,
    maxFloodAttempts: Int,
    timeout: TimeInterval?
  ) async throws -> MessageSentInfo? {
    sendMessageWithRetryInvocations.append(SendMessageWithRetryInvocation(
      destination: destination,
      text: text,
      timestamp: timestamp,
      maxAttempts: maxAttempts,
      floodAfter: floodAfter,
      maxFloodAttempts: maxFloodAttempts,
      timeout: timeout
    ))
    switch stubbedSendMessageWithRetryResult {
    case let .success(info):
      return info
    case let .failure(error):
      throw error
    }
  }
}
