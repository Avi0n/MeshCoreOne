import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("MessagePathViewModel")
@MainActor
struct MessagePathViewModelTests {
  private func createContact(
    prefix: [UInt8],
    name: String,
    type: ContactType = .chat,
    lastAdvertTimestamp: UInt32 = 0,
    latitude: Double = 0,
    longitude: Double = 0,
    isBlocked: Bool = false
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(),
      radioID: UUID(),
      publicKey: Data(prefix + Array(repeating: UInt8(0), count: 32 - prefix.count)),
      name: name,
      typeRawValue: type.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: lastAdvertTimestamp,
      latitude: latitude,
      longitude: longitude,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: isBlocked,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  private func sender(
    senderKeyPrefix: Data?,
    senderNodeName: String? = nil,
    channelIndex: UInt8? = nil
  ) -> MessagePathSender {
    MessagePathSender(message: createMessage(
      senderKeyPrefix: senderKeyPrefix,
      senderNodeName: senderNodeName,
      channelIndex: channelIndex
    ))
  }

  private func createMessage(
    senderKeyPrefix: Data?,
    senderNodeName: String? = nil,
    channelIndex: UInt8? = nil,
    direction: MessageDirection = .incoming
  ) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: UUID(),
      contactID: channelIndex == nil ? UUID() : nil,
      channelIndex: channelIndex,
      text: "Test",
      timestamp: 0,
      createdAt: Date(),
      direction: direction,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: senderKeyPrefix,
      senderNodeName: senderNodeName,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  // MARK: - senderName

  @Test
  func `sender name uses full key prefix match`() {
    let viewModel = MessagePathViewModel()

    let contactA = createContact(prefix: [0xAA, 0x00, 0x00, 0x00, 0x00, 0x00], name: "Alpha")
    let contactB = createContact(prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00], name: "Bravo")

    viewModel.contacts = [contactA, contactB]

    let message = createMessage(senderKeyPrefix: contactB.publicKeyPrefix)

    #expect(viewModel.senderName(for: MessagePathSender(message: message), localDeviceName: "") == "Bravo")
  }

  @Test
  func `sender resolution marks short prefix match as fallback`() {
    let viewModel = MessagePathViewModel()
    let older = createContact(prefix: [0xAA, 0x01], name: "Older", lastAdvertTimestamp: 100)
    let newer = createContact(prefix: [0xAA, 0x02], name: "Newer", lastAdvertTimestamp: 200)
    viewModel.contacts = [older, newer]

    let message = createMessage(senderKeyPrefix: Data([0xAA]))
    let result = viewModel.senderResolution(for: MessagePathSender(message: message), localDeviceName: "")

    #expect(result.displayName == "Newer")
    #expect(result.matchKind == .fallback)
  }

  @Test
  func `sender resolution marks unique short prefix match as exact`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(prefix: [0xAA, 0x01], name: "Alpha")
    viewModel.contacts = [contact]

    let message = createMessage(senderKeyPrefix: Data([0xAA]))
    let result = viewModel.senderResolution(for: MessagePathSender(message: message), localDeviceName: "")

    #expect(result.displayName == "Alpha")
    #expect(result.matchKind == .exact)
  }

  @Test
  func `sender resolution marks full prefix match as exact`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(prefix: [0xAA, 0x01], name: "Alpha")
    viewModel.contacts = [contact]

    let message = createMessage(senderKeyPrefix: contact.publicKeyPrefix)
    let result = viewModel.senderResolution(for: MessagePathSender(message: message), localDeviceName: "")

    #expect(result.displayName == "Alpha")
    #expect(result.matchKind == .exact)
  }

  @Test
  func `sender name returns channel sender node name for channel messages`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    #expect(viewModel.senderName(for: MessagePathSender(message: message), localDeviceName: "") == "RemoteNode")
  }

  @Test
  func `sender name returns unknown when no key prefix match`() {
    let viewModel = MessagePathViewModel()
    viewModel.contacts = [
      createContact(prefix: [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF], name: "Alpha")
    ]

    let message = createMessage(senderKeyPrefix: Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66]))
    #expect(viewModel.senderName(for: MessagePathSender(message: message), localDeviceName: "") == L10n.Chats.Chats.Path.Hop.unknown)
  }

  @Test
  func `sender resolution uses local device name for outgoing channel messages`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(
      senderKeyPrefix: nil,
      senderNodeName: nil,
      channelIndex: 0,
      direction: .outgoing
    )
    let result = viewModel.senderResolution(for: MessagePathSender(message: message), localDeviceName: "Radio")
    #expect(result.displayName == "Radio")
    #expect(result.matchKind == .exact)
  }

  @Test
  func `sender resolution ignores local device name for incoming channel messages`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    let result = viewModel.senderResolution(for: MessagePathSender(message: message), localDeviceName: "Radio")
    #expect(result.displayName == "RemoteNode")
    #expect(result.matchKind == .exact)
  }

  // MARK: - senderNodeID

  @Test
  func `senderNodeID returns hex of first prefix byte`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: Data([0xAB, 0xCD, 0xEF, 0x12]))
    #expect(viewModel.senderNodeID(for: MessagePathSender(message: message)) == "AB")
  }

  @Test
  func `senderNodeID returns nil when no key prefix`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: nil)
    #expect(viewModel.senderNodeID(for: MessagePathSender(message: message)) == nil)
  }

  @Test
  func `senderNodeID returns nil for empty key prefix`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: Data())
    #expect(viewModel.senderNodeID(for: MessagePathSender(message: message)) == nil)
  }

  @Test
  func `senderNodeID formats leading zero correctly`() {
    let viewModel = MessagePathViewModel()
    let message = createMessage(senderKeyPrefix: Data([0x0A]))
    #expect(viewModel.senderNodeID(for: MessagePathSender(message: message)) == "0A")
  }

  // MARK: - locatedSender

  private static let locatedLatitude = 37.7749
  private static let locatedLongitude = -122.4194

  @Test
  func `locatedSender matches DM by key prefix`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(
      prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
      name: "Alpha",
      latitude: Self.locatedLatitude,
      longitude: Self.locatedLongitude
    )
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(for: MessagePathSender(message: createMessage(senderKeyPrefix: contact.publicKeyPrefix)))

    #expect(result?.id == contact.id)
  }

  @Test
  func `locatedSender returns nil for DM prefix match without location`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00], name: "Alpha")
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(for: MessagePathSender(message: createMessage(senderKeyPrefix: contact.publicKeyPrefix)))

    #expect(result == nil)
  }

  @Test
  func `locatedSender matches unique channel sender name with location`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(
      prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
      name: "RemoteNode",
      latitude: Self.locatedLatitude,
      longitude: Self.locatedLongitude
    )
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    )

    #expect(result?.id == contact.id)
  }

  @Test
  func `locatedSender returns nil for unique channel name without location`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00], name: "RemoteNode")
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    )

    #expect(result == nil)
  }

  @Test
  func `locatedSender returns nil when two contacts share the channel sender name`() {
    let viewModel = MessagePathViewModel()
    let located = createContact(
      prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
      name: "Alice",
      latitude: Self.locatedLatitude,
      longitude: Self.locatedLongitude
    )
    let unlocated = createContact(prefix: [0xBB, 0x02, 0x00, 0x00, 0x00, 0x00], name: "Alice")
    viewModel.contacts = [located, unlocated]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "Alice", channelIndex: 0)
    )

    #expect(result == nil)
  }

  @Test
  func `locatedSender returns nil when no contact matches the channel sender name`() {
    let viewModel = MessagePathViewModel()
    viewModel.contacts = [
      createContact(
        prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
        name: "Alpha",
        latitude: Self.locatedLatitude,
        longitude: Self.locatedLongitude
      )
    ]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    )

    #expect(result == nil)
  }

  @Test
  func `locatedSender matches channel sender name case-insensitively`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(
      prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
      name: "RemoteNode",
      latitude: Self.locatedLatitude,
      longitude: Self.locatedLongitude
    )
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "remotenode", channelIndex: 0)
    )

    #expect(result?.id == contact.id)
  }

  @Test
  func `locatedSender includes a unique blocked contact`() {
    let viewModel = MessagePathViewModel()
    let contact = createContact(
      prefix: [0xAA, 0x01, 0x00, 0x00, 0x00, 0x00],
      name: "RemoteNode",
      latitude: Self.locatedLatitude,
      longitude: Self.locatedLongitude,
      isBlocked: true
    )
    viewModel.contacts = [contact]

    let result = viewModel.locatedSender(
      for: sender(senderKeyPrefix: nil, senderNodeName: "RemoteNode", channelIndex: 0)
    )

    #expect(result?.id == contact.id)
  }

  // MARK: - repeaterName

  @Test
  func `repeaterName returns unknown when no contacts match`() {
    let viewModel = MessagePathViewModel()
    viewModel.repeaters = []
    viewModel.discoveredRepeaters = []
    let name = viewModel.repeaterName(for: Data([0x01, 0x02]), userLocation: nil)
    #expect(name == L10n.Chats.Chats.Path.Hop.unknown)
  }

  // MARK: - loadContacts

  @Test
  func `loadContacts with nil dataStore sets isLoading false and clears data`() async {
    let viewModel = MessagePathViewModel()
    let contact = createContact(prefix: [0xAA], name: "Stale", type: .repeater)
    viewModel.contacts = [contact]
    viewModel.repeaters = [contact]
    viewModel.discoveredRepeaters = [
      DiscoveredNodeDTO(
        id: UUID(),
        radioID: UUID(),
        publicKey: Data([0xAA] + Array(repeating: UInt8(0), count: 31)),
        name: "StaleNode",
        typeRawValue: ContactType.repeater.rawValue,
        lastHeard: Date(),
        lastAdvertTimestamp: 0,
        latitude: 0,
        longitude: 0,
        outPathLength: 0,
        outPath: Data(),
        inboundHopCount: nil,
        inboundHopAdvertTimestamp: nil
      )
    ]
    #expect(viewModel.isLoading == true)

    await viewModel.loadContacts(dataStore: nil, radioID: UUID())

    #expect(viewModel.isLoading == false)
    #expect(viewModel.contacts.isEmpty)
    #expect(viewModel.repeaters.isEmpty)
    #expect(viewModel.discoveredRepeaters.isEmpty)
  }

  // MARK: - loadContactsIfNeeded

  private func makeRepeater(prefix: [UInt8], name: String, radioID: UUID) -> ContactDTO {
    let base = createContact(prefix: prefix, name: name, type: .repeater)
    return ContactDTO(
      id: base.id,
      radioID: radioID,
      publicKey: base.publicKey,
      name: base.name,
      typeRawValue: base.typeRawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  @Test
  func `loadContactsIfNeeded skips reload once contacts have loaded`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    try await store.saveContact(makeRepeater(prefix: [0x11], name: "Alpha", radioID: radioID))

    let viewModel = MessagePathViewModel()
    await viewModel.loadContactsIfNeeded(dataStore: store, radioID: radioID)

    #expect(viewModel.isLoading == false)
    #expect(viewModel.repeaters.map(\.name) == ["Alpha"])

    try await store.saveContact(makeRepeater(prefix: [0x22], name: "Bravo", radioID: radioID))

    await viewModel.loadContactsIfNeeded(dataStore: store, radioID: radioID)
    #expect(viewModel.repeaters.map(\.name) == ["Alpha"])
  }

  @Test
  func `loadContactsIfNeeded preserves pre-populated fixture when isLoading is false`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let fixture = createContact(prefix: [0x33], name: "Fixture", type: .repeater)

    let viewModel = MessagePathViewModel()
    viewModel.repeaters = [fixture]
    viewModel.isLoading = false

    await viewModel.loadContactsIfNeeded(dataStore: store, radioID: UUID())

    #expect(viewModel.isLoading == false)
    #expect(viewModel.repeaters.map(\.name) == ["Fixture"])
  }

  @Test
  func `loadContactsIfNeeded retries cleanly after cancellation`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    try await store.saveContact(makeRepeater(prefix: [0x44], name: "Relay", radioID: radioID))

    let viewModel = MessagePathViewModel()
    let cancelledTask = Task { @MainActor in
      await viewModel.loadContactsIfNeeded(dataStore: store, radioID: radioID)
    }
    cancelledTask.cancel()
    await cancelledTask.value

    #expect(viewModel.isLoading == true)
    #expect(viewModel.repeaters.isEmpty)

    await viewModel.loadContactsIfNeeded(dataStore: store, radioID: radioID)

    #expect(viewModel.isLoading == false)
    #expect(viewModel.repeaters.map(\.name) == ["Relay"])
  }
}
