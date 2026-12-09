import AppIntents
import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import Testing

/// `SendMessageIntent` is the safety-critical send: a message reported as sent
/// that wasn't is a safety lie. These tests pin the routing decision, the
/// durable-queue write, and the fail-safe paths where services are nil. A
/// successful send returns no spoken result, so the only honesty surface left is
/// the durable row and its real status. The send's pure classification seam and
/// the `performSend` durable-write seam are exercised with real assertions; the
/// framework-driven confirmation and foreground handoff are verified on device.
@MainActor
struct SendMessageIntentTests {
  private static let radioID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
  private static let sampleV4WithWhitespace =
    #" im4:S[wr7*}F]C)qzB$geYLC[N;DH"~MdZ4^Vt6D=N7y49>]XBco_wR|x(YYqbUgg4B[^yTy3+T|eLd(wioM?ttPFlwJS,<:BIP#671iF,s/H:SK`ICjcEfRTD5I#i|b&>%uXeKNrp8U~$fCAA"#

  // MARK: - Fixtures

  private static func makeContact(
    radioID: UUID = radioID,
    type: ContactType = .chat,
    name: String = "Alice"
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(), radioID: radioID, publicKey: Data(repeating: 0xC1, count: 32), name: name,
      typeRawValue: type.rawValue, flags: 0, outPathLength: 0, outPath: Data(),
      lastAdvertTimestamp: 0, latitude: 0, longitude: 0, lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil, isBlocked: false, isMuted: false, isFavorite: false,
      lastMessageDate: nil, unreadCount: 0
    )
  }

  private static func makeChannel(radioID: UUID = radioID, name: String = "Ops") -> ChannelDTO {
    ChannelDTO(
      id: UUID(), radioID: radioID, index: 0, name: name,
      secret: Data(repeating: 0x5A, count: 16), isEnabled: true,
      lastMessageDate: nil, unreadCount: 0
    )
  }

  private static func makeDevice(
    radioID: UUID = radioID,
    name: String = "Base Camp",
    firmwareVersion: UInt8 = 8
  ) -> DeviceDTO {
    DeviceDTO(
      id: UUID(), radioID: radioID, publicKey: Data(repeating: 0x01, count: 32),
      nodeName: name, firmwareVersion: firmwareVersion,
      firmwareVersionString: firmwareVersion >= 11 ? "1.15.0" : "1.10",
      manufacturerName: "Test", buildDate: "", maxContacts: 100, maxChannels: 16,
      frequency: 0, bandwidth: 0, spreadingFactor: 0, codingRate: 0, txPower: 0,
      maxTxPower: 0, latitude: 0, longitude: 0, blePin: 0, clientRepeat: false,
      pathHashMode: 0, manualAddContacts: false, autoAddConfig: 0, autoAddMaxHops: 0,
      multiAcks: 0, telemetryModeBase: 0, telemetryModeLoc: 0, telemetryModeEnv: 0,
      advertLocationPolicy: 0, lastConnected: Date(), lastContactSync: 0, isActive: true,
      ocvPreset: nil, customOCVArrayString: nil, connectionMethods: []
    )
  }

  /// Seeds an `AppState` with a real `ServiceContainer` over an in-memory store
  /// scoped to `radioID`, at the given rung. Returns the live store so a test
  /// can assert the durable `PendingSend` write.
  private func seedReady(
    _ appState: AppState,
    state: DeviceConnectionState,
    device: DeviceDTO = makeDevice()
  ) throws -> ServiceContainer {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let services = ServiceContainer(
      session: MeshCoreSession(transport: MockTransport()),
      dataStore: PersistenceStore(modelContainer: container),
      radioID: Self.radioID
    )
    appState.connectionManager.setTestState(
      connectionState: state,
      services: services,
      connectedDevice: device
    )
    return services
  }

  // MARK: - Routing (pure)

  @Test func `ready routes to headless queue`() {
    #expect(SendMessageIntent.route(for: .ready) == .headlessQueue)
  }

  @Test func `syncing routes to queue after sync`() {
    #expect(SendMessageIntent.route(for: .syncing) == .queueAfterSync)
  }

  @Test(arguments: [DeviceConnectionState.connected, .connecting])
  func `transient routes to foreground escalation`(_ state: DeviceConnectionState) {
    #expect(SendMessageIntent.route(for: state) == .foregroundEscalate)
  }

  @Test func `disconnected routes to not connected`() {
    #expect(SendMessageIntent.route(for: .disconnected) == .notConnected)
  }

  @Test func `restorable radio foreground escalates never throws`() {
    // A last-connected radio is restorable, so the send hands off to the
    // foregrounded app rather than failing.
    #expect(SendMessageIntent.disconnectedRoute(hasRestorableRadio: true) == .foregroundEscalate)
  }

  @Test func `never connected surfaces not connected`() {
    // No prior radio: retrying alone cannot help, so the send throws.
    #expect(SendMessageIntent.disconnectedRoute(hasRestorableRadio: false) == .notConnected)
  }

  // MARK: - Validation

  @Test func `repeater DM rejected`() throws {
    let repeater = Self.makeContact(type: .repeater)
    let thrown = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(message: "hi", for: .contact(repeater), nodeNameByteCount: 0)
    }
    #expect(try isCase(#require(thrown), .invalidRecipient))
  }

  @Test func `room DM rejected`() throws {
    let room = Self.makeContact(type: .room)
    let thrown = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(message: "hi", for: .contact(room), nodeNameByteCount: 0)
    }
    #expect(try isCase(#require(thrown), .invalidRecipient))
  }

  @Test func `chat DM accepted`() throws {
    try SendMessageIntent.validate(message: "hi", for: .contact(Self.makeContact()), nodeNameByteCount: 0)
  }

  @Test func `overlong channel message rejected`() throws {
    let maxBytes = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: 0)
    let tooLong = String(repeating: "x", count: maxBytes + 1)
    let thrown = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(message: tooLong, for: .channel(Self.makeChannel()), nodeNameByteCount: 0)
    }
    #expect(try isCase(#require(thrown), .messageTooLong))
  }

  @Test func `channel message at limit accepted`() throws {
    let maxBytes = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: 0)
    let atLimit = String(repeating: "x", count: maxBytes)
    try SendMessageIntent.validate(message: atLimit, for: .channel(Self.makeChannel()), nodeNameByteCount: 0)
  }

  @Test func `channel message fitting total but exceeding node name budget rejected`() throws {
    // Firmware prepends `"name: "`, so user text must fit the name-adjusted cap
    // even when it still fits `maxChannelMessageTotalLength`.
    let nodeName = "Base Camp"
    let nodeNameByteCount = nodeName.utf8.count
    let adjustedMax = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: nodeNameByteCount)
    let message = String(repeating: "x", count: adjustedMax + 1)
    #expect(message.utf8.count <= ProtocolLimits.maxChannelMessageTotalLength)

    let thrown = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: message, for: .channel(Self.makeChannel()), nodeNameByteCount: nodeNameByteCount
      )
    }
    #expect(try isCase(#require(thrown), .messageTooLong))
  }

  @Test func `valid over-text-limit v4 MCOimg channel message passes when channel data supported`() throws {
    try SendMessageIntent.validate(
      message: Self.sampleV4WithWhitespace,
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )

    let unsupportedFirmware = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: Self.sampleV4WithWhitespace,
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 8,
        supportsChannelData: false
      )
    }
    #expect(try isCase(#require(unsupportedFirmware), .sendFailed))

    let oversized = "im4:" + String(repeating: "A", count: 300)
    let tooLong = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: oversized,
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 8,
        supportsChannelData: true
      )
    }
    #expect(try isCase(#require(tooLong), .messageTooLong))

    let damaged = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: "im4:!",
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 8,
        supportsChannelData: true
      )
    }
    #expect(try isCase(#require(damaged), .sendFailed))
  }

  @Test func `meshseq channel validation enforces firmware and byte limits`() throws {
    let validSmall = " sq1:#fKAyc7W0pXd1Em&+\"uJPY\" "
    try SendMessageIntent.validate(
      message: validSmall,
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )
    try SendMessageIntent.validate(
      message: validSmall,
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: false
    )

    let largeValidPayload = Data([0x44, 0x50, 0x01, 60, 4, 118]) + Data(repeating: 0x0B, count: 118)
    let largeValid = MeshSeqCodec.textPrefix + Base91.encode(largeValidPayload)
    let legacyRejected = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: largeValid,
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 5,
        supportsChannelData: false
      )
    }
    #expect(try isCase(#require(legacyRejected), .sendFailed))

    let oversized = "sq1:" + String(repeating: "A", count: 300)
    let tooLong = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: oversized,
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 8,
        supportsChannelData: true
      )
    }
    #expect(try isCase(#require(tooLong), .messageTooLong))

    try SendMessageIntent.validate(
      message: "sq1:invalid\\",
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )
    try SendMessageIntent.validate(
      message: "sq1:invalid!",
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )

    let damagedSong = MeshSeqCodec.textPrefix + Base91.encode(Data([0x44, 0x50, 0x80]))
    try SendMessageIntent.validate(
      message: damagedSong,
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )

    let unsupportedSong = MeshSeqCodec.textPrefix + Base91.encode(Data([0x54, 0x50, 0x01, 60, 4, 1, 0x08]))
    try SendMessageIntent.validate(
      message: unsupportedSong,
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )

    try SendMessageIntent.validate(
      message: "sq1:hello",
      for: .channel(Self.makeChannel()),
      nodeNameByteCount: 8,
      supportsChannelData: true
    )

    let lengthBytes = [UInt8(128 | (139 & 0x7F)), UInt8(139 >> 7)]
    let overDatagramBody = Data([0x44, 0x50, 0x11, 60, 81, 1, 0x08, 0x07]) + lengthBytes + Data(repeating: 0x78, count: 139)
    let overDatagram = MeshSeqCodec.textPrefix + Base91.encode(overDatagramBody)
    let overTooLong = #expect(throws: IntentError.self) {
      try SendMessageIntent.validate(
        message: overDatagram,
        for: .channel(Self.makeChannel()),
        nodeNameByteCount: 3,
        supportsChannelData: true,
        senderName: "救援隊"
      )
    }
    #expect(try isCase(#require(overTooLong), .messageTooLong))
  }

  @Test func `ready channel enqueues MeshSeq on v11 and falls back to groupText on legacy firmware`() async throws {
    let song = " sq1:#fKAyc7W0pXd1Em&+\"uJPY\" "
    let canonical = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""

    let v11State = AppState()
    defer { v11State.shutdown() }
    let v11Device = Self.makeDevice(firmwareVersion: 11)
    let v11Services = try seedReady(v11State, state: .ready, device: v11Device)
    try await v11Services.dataStore.saveDevice(v11Device)
    let v11Channel = Self.makeChannel(name: "Ops")
    try await v11Services.dataStore.saveChannel(v11Channel)
    let v11Outcome = try await SendMessageIntent.performSend(
      message: song, recipient: .channel(v11Channel), in: v11State
    )
    #expect(v11Outcome == .queued)
    let v11Saved = try #require(try await v11Services.dataStore.fetchMessages(radioID: Self.radioID, channelIndex: v11Channel.index).first)
    #expect(v11Saved.text == canonical)
    #expect(v11Saved.senderNodeName == v11Device.nodeName)

    let legacyState = AppState()
    defer { legacyState.shutdown() }
    let legacyDevice = Self.makeDevice(firmwareVersion: 10)
    let legacyServices = try seedReady(legacyState, state: .ready, device: legacyDevice)
    try await legacyServices.dataStore.saveDevice(legacyDevice)
    let legacyChannel = Self.makeChannel(name: "Ops")
    try await legacyServices.dataStore.saveChannel(legacyChannel)
    let legacyOutcome = try await SendMessageIntent.performSend(
      message: song, recipient: .channel(legacyChannel), in: legacyState
    )
    #expect(legacyOutcome == .queued)
    let legacySaved = try #require(try await legacyServices.dataStore.fetchMessages(radioID: Self.radioID, channelIndex: legacyChannel.index).first)
    #expect(legacySaved.text == canonical)
    #expect(legacySaved.senderNodeName == nil)
  }

  // MARK: - Error rewrap

  /// `IntentError` is not Equatable (`MeshCoreError` isn't); match cases
  /// structurally and pin the localized `errorDescription`.
  private func isCase(_ error: IntentError, _ expected: IntentError) -> Bool {
    switch (error, expected) {
    case (.notConnected, .notConnected),
         (.invalidRecipient, .invalidRecipient), (.messageTooLong, .messageTooLong),
         (.sendFailed, .sendFailed), (.advertFailed, .advertFailed),
         (.sessionError, .sessionError):
      true
    default:
      false
    }
  }

  @Test func `service errors rewrap to localized intent error`() {
    #expect(isCase(SendMessageIntent.mapToIntentError(MessageServiceError.notConnected), .notConnected))
    #expect(isCase(SendMessageIntent.mapToIntentError(MessageServiceError.messageTooLong), .messageTooLong))
    #expect(isCase(SendMessageIntent.mapToIntentError(MessageServiceError.invalidRecipient), .invalidRecipient))
    #expect(isCase(SendMessageIntent.mapToIntentError(MessageServiceError.channelDataUnsupported), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(MCOImageCodecError.damaged), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(MeshSeqCodecError.damaged), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(MeshSeqCodecError.unsupported), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.channelNotFound), .invalidRecipient))

    // A wrapped session error preserves its underlying MeshCoreError, and the
    // surfaced description routes through L10n (never a raw service string).
    let wrapped = SendMessageIntent.mapToIntentError(MessageServiceError.sessionError(.timeout))
    #expect(isCase(wrapped, .sessionError(.timeout)))
    #expect(wrapped.errorDescription == L10n.Localizable.Error.MeshCore.timeout)
  }

  /// Pins the full `ChannelServiceError` bucketing in `mapToIntentError`: a
  /// bad index reads as an invalid recipient, every local-failure case reads as
  /// a send failure (never a disconnect), and a wrapped session error preserves
  /// its underlying `MeshCoreError`.
  @Test func `channel service errors bucket into intent errors`() {
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.notConnected), .notConnected))
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.invalidChannelIndex), .invalidRecipient))

    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.secretHashingFailed), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.sendFailed("io")), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.syncAlreadyInProgress), .sendFailed))
    #expect(
      isCase(
        SendMessageIntent.mapToIntentError(ChannelServiceError.circuitBreakerOpen(consecutiveFailures: 3)),
        .sendFailed
      )
    )

    let wrapped = SendMessageIntent.mapToIntentError(ChannelServiceError.sessionError(.timeout))
    #expect(isCase(wrapped, .sessionError(.timeout)))
    #expect(wrapped.errorDescription == L10n.Localizable.Error.MeshCore.timeout)
  }

  /// A failure to persist or enqueue a connected send must speak as a send
  /// failure, never "not connected"; the radio is up, the local write failed.
  @Test func `send write failures map to send failed not not connected`() {
    let queuePersistFailed = ChatSendQueueServiceError.persistFailed(underlying: MeshCoreError.timeout)
    #expect(isCase(SendMessageIntent.mapToIntentError(queuePersistFailed), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(MessageServiceError.sendFailed("io")), .sendFailed))
    #expect(isCase(SendMessageIntent.mapToIntentError(ChannelServiceError.saveFailed("io")), .sendFailed))

    // The spoken line routes through L10n, not a raw error string.
    #expect(
      SendMessageIntent.mapToIntentError(queuePersistFailed).errorDescription
        == L10n.Localizable.Error.Intent.sendFailed
    )

    // A genuine not-connected from the queue still reads as not connected.
    #expect(isCase(SendMessageIntent.mapToIntentError(ChatSendQueueServiceError.notConnected), .notConnected))

    // An unrecognized error during a send is a send failure, not a disconnect.
    let unknown = NSError(domain: "test", code: 1)
    #expect(isCase(SendMessageIntent.mapToIntentError(unknown), .sendFailed))
  }

  // MARK: - .ready DM enqueue (durable write)

  @Test func `ready DM enqueues pending send`() async throws {
    let appState = AppState()
    let services = try seedReady(appState, state: .ready)
    let contact = Self.makeContact(name: "Alice")
    try await services.dataStore.saveContact(contact)

    let outcome = try await SendMessageIntent.performSend(
      message: "on my way", recipient: .contact(contact), in: appState
    )
    #expect(outcome == .queued)

    // The durable PendingSend row is what survives a drop and drains at .ready.
    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.count == 1)
  }

  // MARK: - Conversation list refresh

  @Test func `ready send bumps conversations version so the list refreshes`() async throws {
    // A headless send writes the message row but, unlike an in-app send, never
    // crosses the chat view model. Without an explicit refresh the Chats list
    // keeps its cached snapshot, so the preview stays stale until an unrelated
    // reload fires. The send must announce the change itself.
    let appState = AppState()
    let services = try seedReady(appState, state: .ready)
    let contact = Self.makeContact(name: "Alice")
    try await services.dataStore.saveContact(contact)
    let before = appState.conversationsVersion

    let outcome = try await SendMessageIntent.performSend(
      message: "on my way", recipient: .contact(contact), in: appState
    )

    #expect(outcome == .queued)
    #expect(appState.conversationsVersion > before)
  }

  @Test func `must foreground does not bump conversations version`() async throws {
    // A nil-services re-read returns `.mustForeground` before any write, so
    // there is nothing to announce and the list must not be reloaded.
    let appState = AppState()
    let before = appState.conversationsVersion

    let outcome = try await SendMessageIntent.performSend(
      message: "on my way", recipient: .contact(Self.makeContact()), in: appState
    )

    #expect(outcome == .mustForeground)
    #expect(appState.conversationsVersion == before)
  }

  // MARK: - .ready channel enqueue (durable write)

  @Test func `ready channel enqueues pending send`() async throws {
    let appState = AppState()
    let services = try seedReady(appState, state: .ready)
    let channel = Self.makeChannel(name: "Ops")
    try await services.dataStore.saveChannel(channel)

    let outcome = try await SendMessageIntent.performSend(
      message: "radio check", recipient: .channel(channel), in: appState
    )
    #expect(outcome == .queued)

    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.count == 1)
  }

  @Test func `ready channel enqueues over-text-limit v4 MCOimg when firmware supports channel data`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let device = Self.makeDevice(firmwareVersion: 11)
    let services = try seedReady(appState, state: .ready, device: device)
    try await services.dataStore.saveDevice(device)
    let channel = Self.makeChannel(name: "Ops")
    try await services.dataStore.saveChannel(channel)

    let trimmed = Self.sampleV4WithWhitespace.trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(trimmed.utf8.count > ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: device.nodeName.utf8.count))

    let outcome = try await SendMessageIntent.performSend(
      message: Self.sampleV4WithWhitespace, recipient: .channel(channel), in: appState
    )
    #expect(outcome == .queued)

    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.count == 1)
    let messages = try await services.dataStore.fetchMessages(radioID: Self.radioID, channelIndex: channel.index)
    #expect(messages.count == 1)
    #expect(messages.first?.text == trimmed)
    #expect(messages.first?.senderNodeName == device.nodeName)
  }

  @Test func `ready channel rejects v4 MCOimg on legacy firmware without writing pending send`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let device = Self.makeDevice(firmwareVersion: 10)
    let services = try seedReady(appState, state: .ready, device: device)
    try await services.dataStore.saveDevice(device)
    let channel = Self.makeChannel(name: "Ops")
    try await services.dataStore.saveChannel(channel)

    let thrown = await #expect(throws: IntentError.self) {
      try await SendMessageIntent.performSend(
        message: Self.sampleV4WithWhitespace, recipient: .channel(channel), in: appState
      )
    }
    #expect(try isCase(#require(thrown), .sendFailed))
    #expect(try await services.dataStore.fetchPendingSends(radioID: Self.radioID).isEmpty)
    #expect(try await services.dataStore.fetchMessages(radioID: Self.radioID, channelIndex: channel.index).isEmpty)
  }

  // MARK: - channel length re-validated against the live node name at send time

  @Test func `channel message revalidated against live node name at send time`() async throws {
    // A message sized to the zero-node-name budget clears the pre-confirmation
    // validate, but the live radio ("Base Camp") shrinks the on-air budget by
    // the prepended "<NodeName>: ". performSend must re-validate and reject it
    // rather than enqueue a message the firmware would silently truncate.
    let appState = AppState()
    let services = try seedReady(appState, state: .ready)
    let channel = Self.makeChannel(name: "Ops")
    try await services.dataStore.saveChannel(channel)

    let overBudget = String(repeating: "x", count: ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: 0))

    let thrown = await #expect(throws: IntentError.self) {
      try await SendMessageIntent.performSend(
        message: overBudget, recipient: .channel(channel), in: appState
      )
    }
    #expect(try isCase(#require(thrown), .messageTooLong))

    // The reject precedes the durable write, so nothing is enqueued.
    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.isEmpty)
  }

  // MARK: - Enqueue failure

  @Test(arguments: [false, true])
  func `enqueue failure retains one failed Message and reports send failed`(isChannel: Bool) async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let services = try seedReady(appState, state: .ready)
    let contact = Self.makeContact()
    let channel = Self.makeChannel()
    try await services.dataStore.saveContact(contact)
    try await services.dataStore.saveChannel(channel)
    await services.dataStore.setPendingSendInsertHandler { throw CocoaError(.fileWriteUnknown) }
    let recipient: MessageRecipient = isChannel ? .channel(channel) : .contact(contact)
    let text = "Keep one failed Message"

    let thrown = await #expect(throws: IntentError.self) {
      try await SendMessageIntent.performSend(message: text, recipient: recipient, in: appState)
    }

    #expect(try isCase(#require(thrown), .sendFailed))
    let messages = if isChannel {
      try await services.dataStore.fetchMessages(radioID: Self.radioID, channelIndex: channel.index)
    } else {
      try await services.dataStore.fetchMessages(contactID: contact.id)
    }
    #expect(messages.count == 1)
    let message = try #require(messages.first)
    #expect(message.text == text)
    #expect(message.status == .failed)
    #expect(!message.failureSeen)
    #expect(try await services.dataStore.fetchPendingSends(radioID: Self.radioID).isEmpty)
    if !isChannel {
      #expect(try await services.dataStore.fetchContact(id: contact.id)?.lastMessageDate == message.date)
    }
  }

  // MARK: - .syncing takes the queue

  @Test func `syncing enqueues pending send`() async throws {
    let appState = AppState()
    let services = try seedReady(appState, state: .syncing)
    let contact = Self.makeContact(name: "Bravo")
    try await services.dataStore.saveContact(contact)

    // The .syncing rung classifies as .queueAfterSync, which shares the queue
    // branch with .ready: the durable row is written either way.
    #expect(SendMessageIntent.route(for: .syncing) == .queueAfterSync)
    let outcome = try await SendMessageIntent.performSend(
      message: "staging", recipient: .contact(contact), in: appState
    )
    #expect(outcome == .queued)

    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.count == 1)
  }

  // MARK: - services-nil during confirmation re-routes to foreground (no fabricated queued)

  @Test func `services nil after classify routes to foreground not A silent enqueue`() async throws {
    let appState = AppState()
    // Classified .ready with a live service, then the radio drops during the
    // confirmation await: services go nil. performSend must report
    // .mustForeground, never a "queued" for a send that never enqueued.
    _ = try seedReady(appState, state: .ready)
    let contact = Self.makeContact()
    appState.connectionManager.setTestState(services: .some(nil))

    let outcome = try await SendMessageIntent.performSend(
      message: "dropped", recipient: .contact(contact), in: appState
    )
    #expect(outcome == .mustForeground)
  }

  // MARK: - radio switch during confirmation re-routes to foreground (no cross-radio enqueue)

  @Test func `recipient from another radio routes to foreground not A cross radio enqueue`() async throws {
    let appState = AppState()
    // Live radio is B (the seeded service and connected device). The recipient
    // was resolved against radio A before the confirmation await, so enqueuing
    // would scope the message row to A and the PendingSend to B, mis-routing
    // the send. performSend must report .mustForeground and write nothing.
    let services = try seedReady(appState, state: .ready)
    let otherRadioID = try #require(UUID(uuidString: "55555555-5555-5555-5555-555555555555"))
    let contact = Self.makeContact(radioID: otherRadioID)

    let outcome = try await SendMessageIntent.performSend(
      message: "switched radios", recipient: .contact(contact), in: appState
    )
    #expect(outcome == .mustForeground)

    let pending = try await services.dataStore.fetchPendingSends(radioID: Self.radioID)
    #expect(pending.isEmpty)
    let otherPending = try await services.dataStore.fetchPendingSends(radioID: otherRadioID)
    #expect(otherPending.isEmpty)
  }

  // MARK: - bare .connected with no services never silently enqueues

  @Test func `connected without services never enqueues`() async throws {
    let appState = AppState()
    // Bare .connected: the rung is set before services are built, so services
    // can be nil. The route classifies .foregroundEscalate (never the queue),
    // and even if performSend were reached it returns .mustForeground.
    appState.connectionManager.setTestState(
      connectionState: .connected, services: .some(nil), connectedDevice: Self.makeDevice()
    )
    #expect(SendMessageIntent.route(for: .connected) == .foregroundEscalate)

    let outcome = try await SendMessageIntent.performSend(
      message: "nope", recipient: .contact(Self.makeContact()), in: appState
    )
    #expect(outcome == .mustForeground)
  }

  // MARK: - Execution modes (iOS 26)

  @Test func `supported modes is background and dynamic foreground`() {
    if #available(iOS 26, *) {
      #expect(SendMessageIntent.supportedModes == [.background, .foreground(.dynamic)])
    }
  }
}
