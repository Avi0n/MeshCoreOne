import CoreLocation
import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import Testing

// MARK: - Test Helpers

private func createContact(
  id: UUID = UUID(),
  radioID: UUID = UUID(),
  publicKey: Data? = nil,
  name: String = "TestContact",
  type: ContactType = .chat,
  isFavorite: Bool = false,
  isBlocked: Bool = false,
  lastAdvertTimestamp: UInt32 = 0,
  latitude: Double = 0,
  longitude: Double = 0,
  lastModified: UInt32 = 0,
  outPathLength: UInt8 = 0
) -> ContactDTO {
  ContactDTO(
    id: id,
    radioID: radioID,
    publicKey: publicKey ?? Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
    name: name,
    typeRawValue: type.rawValue,
    flags: 0,
    outPathLength: outPathLength,
    outPath: Data(),
    lastAdvertTimestamp: lastAdvertTimestamp,
    latitude: latitude,
    longitude: longitude,
    lastModified: lastModified,
    lastHeardTimestamp: nil,
    nickname: nil,
    isBlocked: isBlocked,
    isMuted: false,
    isFavorite: isFavorite,
    lastMessageDate: nil,
    unreadCount: 0
  )
}

// MARK: - ContactsViewModel Tests

@Suite("ContactsViewModel Tests")
@MainActor
struct ContactsViewModelTests {
  @Test
  func `sensors have their own segment and remain searchable favorites`() {
    let model = ContactsViewModel()
    let sensor = createContact(name: "Sensor", type: .sensor, isFavorite: true)
    model.contacts = [sensor, createContact(type: .chat), createContact(type: .repeater), createContact(type: .room)]
    func filtered(_ segment: NodeSegment, search: String = "") -> [UUID] {
      model.filteredContacts(searchText: search, segment: segment, sortOrder: .name, userLocation: nil).map(\.id)
    }
    #expect(filtered(.sensors) == [sensor.id])
    #expect(filtered(.favorites) == [sensor.id])
    #expect(!filtered(.contacts).contains(sensor.id))
    #expect(!filtered(.repeaters).contains(sensor.id))
    #expect(!filtered(.rooms).contains(sensor.id))
    #expect(filtered(.contacts, search: "Sensor") == [sensor.id])
  }

  // MARK: - Initial State

  @Test
  func `hasLoadedOnce starts false`() {
    let viewModel = ContactsViewModel()
    #expect(viewModel.hasLoadedOnce == false)
  }

  @Test
  func `isLoading starts false`() {
    let viewModel = ContactsViewModel()
    #expect(viewModel.isLoading == false)
  }

  @Test
  func `contacts starts empty`() {
    let viewModel = ContactsViewModel()
    #expect(viewModel.contacts.isEmpty)
  }

  // MARK: - Guard Behavior

  @Test
  func `loadContacts with nil dataStore returns early without setting hasLoadedOnce`() async {
    let viewModel = ContactsViewModel()
    await viewModel.loadContacts(radioID: UUID())

    #expect(viewModel.contacts.isEmpty)
    #expect(viewModel.hasLoadedOnce == false)
    #expect(viewModel.isLoading == false)
  }

  @Test
  func `syncContacts with nil contactService returns early`() async {
    let viewModel = ContactsViewModel()
    await viewModel.syncContacts(radioID: UUID())

    #expect(viewModel.isSyncing == false)
    #expect(viewModel.syncProgress == nil)
  }

  @Test
  func `toggleFavorite with nil contactService returns early`() async {
    let viewModel = ContactsViewModel()
    let contact = createContact(name: "Test")
    await viewModel.toggleFavorite(contact: contact)

    #expect(viewModel.togglingFavoriteID == nil)
    #expect(viewModel.errorMessage == nil)
  }

  // MARK: - hasFavorites

  @Test
  func `hasFavorites is false with no favorites`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", isFavorite: false),
      createContact(radioID: deviceID, name: "Bob", isFavorite: false)
    ]
    #expect(viewModel.hasFavorites == false)
  }

  @Test
  func `hasFavorites is false when contacts empty`() {
    let viewModel = ContactsViewModel()
    #expect(viewModel.hasFavorites == false)
  }

  @Test
  func `hasFavorites is true when a favorite exists`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", isFavorite: false),
      createContact(radioID: deviceID, name: "Bob", isFavorite: true)
    ]
    #expect(viewModel.hasFavorites == true)
  }

  // MARK: - Filtering by Segment

  @Test
  func `filteredContacts favorites segment returns only favorites`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", isFavorite: true),
      createContact(radioID: deviceID, name: "Bob", isFavorite: false),
      createContact(radioID: deviceID, name: "Charlie", isFavorite: true)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .favorites,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.count == 2)
    let names = result.map(\.name)
    #expect(names.contains("Alice"))
    #expect(names.contains("Charlie"))
    #expect(!names.contains("Bob"))
  }

  @Test
  func `filteredContacts contacts segment returns only chat type`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", type: .chat),
      createContact(radioID: deviceID, name: "Relay1", type: .repeater),
      createContact(radioID: deviceID, name: "Room1", type: .room)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.count == 1)
    #expect(result.first?.name == "Alice")
  }

  @Test
  func `filteredContacts repeaters segment returns only repeater type`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", type: .chat),
      createContact(radioID: deviceID, name: "Relay1", type: .repeater),
      createContact(radioID: deviceID, name: "Relay2", type: .repeater),
      createContact(radioID: deviceID, name: "Room1", type: .room)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .repeaters,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.count == 2)
    #expect(result.allSatisfy { $0.type == .repeater })
  }

  @Test
  func `filteredContacts rooms segment returns only room type`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", type: .chat),
      createContact(radioID: deviceID, name: "Relay1", type: .repeater),
      createContact(radioID: deviceID, name: "Room1", type: .room),
      createContact(radioID: deviceID, name: "Room2", type: .room)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .rooms,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.count == 2)
    #expect(result.allSatisfy { $0.type == .room })
  }

  // MARK: - Filtering by Search Text

  @Test
  func `filteredContacts with search text ignores segment and filters by name`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Alice", type: .chat),
      createContact(radioID: deviceID, name: "Relay-Alpha", type: .repeater),
      createContact(radioID: deviceID, name: "Bob", type: .chat)
    ]

    // Search for "al" should match Alice and Relay-Alpha, ignoring segment filter
    let result = viewModel.filteredContacts(
      searchText: "al",
      segment: .contacts,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.count == 2)
    let names = result.map(\.name)
    #expect(names.contains("Alice"))
    #expect(names.contains("Relay-Alpha"))
  }

  @Test
  func `filteredContacts with no matching search returns empty`() {
    let viewModel = ContactsViewModel()
    viewModel.contacts = [
      createContact(name: "Alice"),
      createContact(name: "Bob")
    ]

    let result = viewModel.filteredContacts(
      searchText: "zzz",
      segment: .contacts,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.isEmpty)
  }

  @Test
  func `filteredContacts search returns every segment while another segment stays selected`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Ada", type: .chat, isFavorite: true),
      createContact(radioID: deviceID, name: "Adage", type: .repeater),
      createContact(radioID: deviceID, name: "Adapter", type: .room),
      createContact(radioID: deviceID, name: "General", type: .chat)
    ]

    let names = viewModel.filteredContacts(
      searchText: "Ada",
      segment: .rooms,
      sortOrder: .name,
      userLocation: nil
    ).map(\.name)

    #expect(names == ["Ada", "Adage", "Adapter"])
  }

  @Test
  func `filteredContacts whitespace query does not fall back to the selected segment`() {
    let viewModel = ContactsViewModel()
    viewModel.contacts = [
      createContact(name: "Ada", type: .chat),
      createContact(name: "Adapter", type: .room)
    ]

    let whitespace = viewModel.filteredContacts(
      searchText: "   ",
      segment: .rooms,
      sortOrder: .name,
      userLocation: nil
    )
    let resumed = viewModel.filteredContacts(
      searchText: "",
      segment: .rooms,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(whitespace.isEmpty)
    #expect(resumed.map(\.name) == ["Adapter"])
  }

  // MARK: - Sorting

  @Test
  func `filteredContacts sorted by name returns alphabetical order`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Charlie", type: .chat),
      createContact(radioID: deviceID, name: "Alice", type: .chat),
      createContact(radioID: deviceID, name: "Bob", type: .chat)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .name,
      userLocation: nil
    )

    #expect(result.map(\.name) == ["Alice", "Bob", "Charlie"])
  }

  @Test
  func `filteredContacts sorted by lastAdvert returns most recent first`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Old", type: .chat, lastAdvertTimestamp: 1_700_000_100),
      createContact(radioID: deviceID, name: "Recent", type: .chat, lastAdvertTimestamp: 1_700_000_300),
      createContact(radioID: deviceID, name: "Middle", type: .chat, lastAdvertTimestamp: 1_700_000_200)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .lastHeard,
      userLocation: nil
    )

    #expect(result.map(\.name) == ["Recent", "Middle", "Old"])
  }

  @Test
  func `filteredContacts sorted by distance falls back to name without location`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "Charlie", type: .chat),
      createContact(radioID: deviceID, name: "Alice", type: .chat)
    ]

    // No user location → falls back to name sort
    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .distance,
      userLocation: nil
    )

    #expect(result.map(\.name) == ["Alice", "Charlie"])
  }

  @Test
  func `filteredContacts sorted by distance with user location orders by proximity`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    // San Francisco
    let userLocation = CLLocation(latitude: 37.7749, longitude: -122.4194)

    viewModel.contacts = [
      // New York (~4100km away)
      createContact(radioID: deviceID, name: "FarAway", type: .chat, latitude: 40.7128, longitude: -74.0060),
      // Oakland (~13km away)
      createContact(radioID: deviceID, name: "Nearby", type: .chat, latitude: 37.8044, longitude: -122.2712)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .distance,
      userLocation: userLocation
    )

    #expect(result.first?.name == "Nearby")
    #expect(result.last?.name == "FarAway")
  }

  @Test
  func `filteredContacts sorted by hops returns fewest first with flood-routed last`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    let floodSentinel: UInt8 = 0xFF
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "ThreeHop", type: .chat, outPathLength: 3),
      createContact(radioID: deviceID, name: "Flood", type: .chat, outPathLength: floodSentinel),
      createContact(radioID: deviceID, name: "OneHop", type: .chat, outPathLength: 1)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .hops,
      userLocation: nil
    )

    #expect(result.map(\.name) == ["OneHop", "ThreeHop", "Flood"])
  }

  @Test
  func `filteredContacts sorted by hops breaks ties by distance, including the flood group`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    let floodSentinel: UInt8 = 0xFF
    let userLocation = CLLocation(latitude: 0, longitude: 0)
    viewModel.contacts = [
      createContact(radioID: deviceID, name: "FarFlood", type: .chat, latitude: 0, longitude: 5, outPathLength: floodSentinel),
      createContact(radioID: deviceID, name: "FarSameHop", type: .chat, latitude: 0, longitude: 1, outPathLength: 2),
      createContact(radioID: deviceID, name: "NearSameHop", type: .chat, latitude: 0, longitude: 0.1, outPathLength: 2),
      createContact(radioID: deviceID, name: "NearFlood", type: .chat, latitude: 0, longitude: 0.5, outPathLength: floodSentinel)
    ]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .hops,
      userLocation: userLocation
    )

    // Direct nodes first, nearest-first; flood group last, nearest-first.
    #expect(result.map(\.name) == ["NearSameHop", "FarSameHop", "NearFlood", "FarFlood"])
  }

  @Test
  func `filteredContacts sorted by hops orders a flood node by its known inbound hop count`() {
    let viewModel = ContactsViewModel()
    let deviceID = UUID()
    let floodSentinel: UInt8 = 0xFF
    let oneHop = createContact(radioID: deviceID, name: "OneHop", type: .chat, outPathLength: 1)
    let floodTwoInbound = createContact(radioID: deviceID, name: "FloodTwoInbound", type: .chat, outPathLength: floodSentinel)
    let threeHop = createContact(radioID: deviceID, name: "ThreeHop", type: .chat, outPathLength: 3)
    let floodUnknown = createContact(radioID: deviceID, name: "FloodUnknown", type: .chat, outPathLength: floodSentinel)
    viewModel.contacts = [floodUnknown, threeHop, floodTwoInbound, oneHop]

    // One flood node was heard two hops away via an advert; the other never was.
    viewModel.inboundHopByKey = [floodTwoInbound.publicKey: 2]

    let result = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .hops,
      userLocation: nil
    )

    // The flood node interleaves by its inbound count; only the unknown flood node sorts last.
    #expect(result.map(\.name) == ["OneHop", "FloodTwoInbound", "ThreeHop", "FloodUnknown"])
  }

  // MARK: - Upsert

  @Test
  func `upsert appends a contact that is not already in the list`() {
    let viewModel = ContactsViewModel()
    let existing = createContact(name: "Alex")
    let added = createContact(name: "Sam")
    viewModel.contacts = [existing]
    viewModel.pendingRemovalIDs = [added.id]

    viewModel.upsert(added)

    #expect(viewModel.contacts.map(\.id) == [existing.id, added.id])
    #expect(!viewModel.pendingRemovalIDs.contains(added.id))
  }

  @Test
  func `upsert replaces an existing contact with the same id`() {
    let viewModel = ContactsViewModel()
    let original = createContact(name: "Alex")
    let updated = createContact(
      id: original.id,
      radioID: original.radioID,
      publicKey: original.publicKey,
      name: "Alex Updated"
    )
    viewModel.contacts = [original]

    viewModel.upsert(updated)

    #expect(viewModel.contacts.count == 1)
    #expect(viewModel.contacts.first?.name == "Alex Updated")
    #expect(viewModel.contacts.first?.id == original.id)
  }

  @Test
  func `upsert replaces an existing contact with the same public key and radio`() {
    let viewModel = ContactsViewModel()
    let radioID = UUID()
    let publicKey = Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) })
    let original = createContact(radioID: radioID, publicKey: publicKey, name: "Alex")
    let updated = createContact(
      id: UUID(),
      radioID: radioID,
      publicKey: publicKey,
      name: "Sam"
    )
    viewModel.contacts = [original]

    viewModel.upsert(updated)

    #expect(viewModel.contacts.count == 1)
    #expect(viewModel.contacts.first?.id == updated.id)
    #expect(viewModel.contacts.first?.name == "Sam")
  }

  @Test
  func `loadContacts keeps an upserted contact until the fetch includes it`() async throws {
    let radioID = UUID()
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let existing = createContact(radioID: radioID, name: "Alex")
    let added = createContact(radioID: radioID, name: "Sam")
    try await store.saveContact(existing)

    let viewModel = ContactsViewModel()
    viewModel.configure(
      dataStore: { store },
      contactService: { nil },
      advertisementService: { nil }
    )
    await viewModel.loadContacts(radioID: radioID)
    viewModel.upsert(added)

    await viewModel.loadContacts(radioID: radioID)
    let visible = viewModel.filteredContacts(
      searchText: "",
      segment: .contacts,
      sortOrder: .name,
      userLocation: nil
    )
    #expect(Set(visible.map(\.id)) == Set([existing.id, added.id]))

    try await store.saveContact(added)
    await viewModel.loadContacts(radioID: radioID)
    #expect(viewModel.contacts.filter { $0.id == added.id }.count == 1)
  }

  @Test
  func `admitIfAbsent keeps a contact the list does not show until the fetch includes it`() async throws {
    let radioID = UUID()
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let existing = createContact(radioID: radioID, name: "Alex")
    let added = createContact(radioID: radioID, name: "Sam")
    try await store.saveContact(existing)

    let viewModel = ContactsViewModel()
    viewModel.configure(
      dataStore: { store },
      contactService: { nil },
      advertisementService: { nil }
    )
    await viewModel.loadContacts(radioID: radioID)
    viewModel.admitIfAbsent(added)

    await viewModel.loadContacts(radioID: radioID)
    #expect(Set(viewModel.contacts.map(\.id)) == Set([existing.id, added.id]))

    try await store.saveContact(added)
    await viewModel.loadContacts(radioID: radioID)
    #expect(viewModel.contacts.filter { $0.id == added.id }.count == 1)
  }

  @Test
  func `admitIfAbsent does not restore a listed contact after delete or a radio switch`() async throws {
    let radioID = UUID()
    let otherRadioID = UUID()
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let listed = createContact(radioID: radioID, name: "Alex")
    try await store.saveContact(listed)

    let viewModel = ContactsViewModel()
    viewModel.configure(
      dataStore: { store },
      contactService: { nil },
      advertisementService: { nil }
    )
    await viewModel.loadContacts(radioID: radioID)
    viewModel.admitIfAbsent(listed)

    await viewModel.loadContacts(radioID: otherRadioID)
    #expect(viewModel.contacts.isEmpty)

    await viewModel.loadContacts(radioID: radioID)
    #expect(viewModel.contacts.map(\.id) == [listed.id])

    try await store.deleteContact(id: listed.id)
    await viewModel.loadContacts(radioID: radioID)
    #expect(viewModel.contacts.isEmpty)
  }

  @Test
  func `admitIfAbsent does not pin a new id for a listed public key and radio`() async throws {
    let radioID = UUID()
    let publicKey = Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) })
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let original = createContact(radioID: radioID, publicKey: publicKey, name: "Alex")
    let sameNode = createContact(id: UUID(), radioID: radioID, publicKey: publicKey, name: "Sam")
    try await store.saveContact(original)

    let viewModel = ContactsViewModel()
    viewModel.configure(
      dataStore: { store },
      contactService: { nil },
      advertisementService: { nil }
    )
    await viewModel.loadContacts(radioID: radioID)
    viewModel.admitIfAbsent(sameNode)

    #expect(viewModel.contacts.map(\.id) == [original.id])
    #expect(viewModel.contacts.map(\.name) == ["Alex"])

    try await store.deleteContact(id: original.id)
    await viewModel.loadContacts(radioID: radioID)
    #expect(viewModel.contacts.isEmpty)
  }

  @Test
  func `admitIfAbsent pin for one radio stays out of another radio load`() async throws {
    let radioA = UUID()
    let radioB = UUID()
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let pin = createContact(radioID: radioA, name: "Pin")

    let viewModel = ContactsViewModel()
    viewModel.configure(
      dataStore: { store },
      contactService: { nil },
      advertisementService: { nil }
    )
    viewModel.admitIfAbsent(pin)

    await viewModel.loadContacts(radioID: radioB)
    #expect(viewModel.contacts.isEmpty)

    await viewModel.loadContacts(radioID: radioA)
    #expect(viewModel.contacts.map(\.id) == [pin.id])
  }

  @Test
  func `membership ignores ineligible types, V-contacts, and missing services`() async throws {
    let model = ContactsViewModel()
    let sensor = createContact(type: .sensor)
    model.contacts = [sensor]
    await model.setWatchlistMembership(sensor, isMember: true)
    #expect(model.contacts == [sensor])
    #expect(model.errorMessage == nil)
    #expect(model.togglingWatchlistID == nil)

    let repeater = createContact(type: .repeater)
    model.contacts = [repeater]
    model.configure(dataStore: { nil }, contactService: { nil }, advertisementService: { nil })
    await model.setWatchlistMembership(repeater, isMember: true)
    #expect(model.contacts == [repeater])
    #expect(!model.contacts[0].isMyNode)
    #expect(model.errorMessage == nil)
    #expect(model.togglingWatchlistID == nil)

    let radioID = UUID()
    let services = try await ServiceContainer.forTesting(
      session: MeshCoreSession(transport: MockTransport()), radioID: radioID
    )
    let device = DeviceDTO(from: Device(
      id: radioID,
      radioID: radioID,
      publicKey: Data(repeating: 0x22, count: 32),
      nodeName: "Radio"
    ))
    try await services.dataStore.saveDevice(device)
    let vKey = try #require(VContactIdentity.publicKey(forSelfPublicKey: device.publicKey))
    let vContact = ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: vKey,
      name: "CLI",
      typeRawValue: ContactType.chat.rawValue,
      lastHeardTimestamp: 40
    ))
    try await services.dataStore.saveContact(vContact)
    model.configure(
      dataStore: { services.dataStore },
      contactService: { services.contactService },
      advertisementService: { nil }
    )
    await model.loadContacts(radioID: radioID)
    #expect(model.loadedPublicKey(for: radioID) == device.publicKey)
    #expect(model.loadedPublicKey(for: UUID()) == nil)

    await model.setWatchlistMembership(vContact, isMember: true)
    #expect(model.contacts.first(where: { $0.id == vContact.id })?.isMyNode == false)
    #expect(model.togglingWatchlistID == nil)
  }

  @Test
  func `a busy row does not change membership and a remove uses the saved contact`() async throws {
    let radioID = UUID()
    let services = try await ServiceContainer.forTesting(
      session: MeshCoreSession(transport: MockTransport()), radioID: radioID
    )
    let store = services.dataStore
    let saved = try await store.saveContact(radioID: radioID, from: ContactFrame(
      publicKey: Data(repeating: 0x44, count: ProtocolLimits.publicKeySize),
      type: .repeater,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      name: "Ridge",
      lastAdvertTimestamp: 1,
      latitude: 0,
      longitude: 0,
      lastModified: 1
    ))
    _ = try await store.updateWatchlistFirmware(contactID: saved.id, radioID: radioID, version: "")
    let marked = try await store.updateWatchlistMembership(contactID: saved.id, radioID: radioID, isMember: true)
    let model = ContactsViewModel()
    model.configure(
      dataStore: { store },
      contactService: { services.contactService },
      advertisementService: { nil }
    )
    model.contacts = [marked]
    model.togglingFavoriteID = marked.id
    await model.setWatchlistMembership(marked, isMember: false)
    #expect(model.contacts[0].isMyNode)
    #expect(model.togglingWatchlistID == nil)

    model.togglingFavoriteID = nil
    model.togglingWatchlistID = marked.id
    await model.setWatchlistMembership(marked, isMember: false)
    #expect(model.contacts[0].isMyNode)

    model.togglingWatchlistID = nil
    await model.setWatchlistMembership(model.contacts[0], isMember: false)
    #expect(model.errorMessage == nil)
    #expect(!model.contacts[0].isMyNode)
    #expect(model.contacts[0].myNodeFirmwareVersion == "")
    #expect(model.togglingWatchlistID == nil)

    let missing = createContact(radioID: radioID, type: .repeater)
    model.contacts = [missing]
    await model.setWatchlistMembership(missing, isMember: true)
    let membershipError = try #require(model.errorMessage)
    #expect(!model.contacts[0].isMyNode)
    #expect(model.togglingWatchlistID == nil)

    await model.loadContacts(radioID: radioID)
    #expect(model.errorMessage == membershipError)
  }

  @Test
  func `setWatchlistMembership adds and removes an eligible non-V-contact companion`() async throws {
    let radioID = UUID()
    let transport = MockTransport()
    let session = MeshCoreSession(transport: transport)
    let startTask = Task { try await session.start() }
    try await waitUntil("appStart sent") { await transport.sentData.count == 1 }
    var selfInfo = Data([ResponseCode.selfInfo.rawValue, 1, 22, 22])
    selfInfo.append(Data(repeating: 0x01, count: 32))
    selfInfo.append(contentsOf: Data(repeating: 0, count: 12))
    selfInfo.append(contentsOf: withUnsafeBytes(of: UInt32(915_000).littleEndian) { Array($0) })
    selfInfo.append(contentsOf: withUnsafeBytes(of: UInt32(125_000).littleEndian) { Array($0) })
    selfInfo.append(contentsOf: [7, 5])
    selfInfo.append(contentsOf: "Test".utf8)
    await transport.simulateReceive(selfInfo)
    try await startTask.value
    defer { Task { await session.stop() } }

    let services = try await ServiceContainer.forTesting(session: session, radioID: radioID)
    let selfKey = Data(repeating: 0x22, count: ProtocolLimits.publicKeySize)
    try await services.dataStore.saveDevice(DeviceDTO(from: Device(
      id: radioID, radioID: radioID, publicKey: selfKey, nodeName: "Radio"
    )))
    let companion = ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data(repeating: 0x56, count: ProtocolLimits.publicKeySize),
      name: "Buddy",
      typeRawValue: ContactType.chat.rawValue,
      lastHeardTimestamp: 40
    ))
    try await services.dataStore.saveContact(companion)

    let model = ContactsViewModel()
    model.configure(
      dataStore: { services.dataStore },
      contactService: { services.contactService },
      advertisementService: { nil }
    )
    await model.loadContacts(radioID: radioID)

    let sentBefore = await transport.sentData.count
    let addTask = Task {
      await model.setWatchlistMembership(companion, isMember: true)
    }
    try await waitUntil("initial getContactByKey sent") { await transport.sentData.count == sentBefore + 1 }
    await transport.simulateReceive(makeCompanionPacket(publicKey: companion.publicKey, flags: 0, name: "Buddy"))
    try await waitUntil("updateContact sent") { await transport.sentData.count == sentBefore + 2 }
    await transport.simulateReceive(Data([ResponseCode.ok.rawValue]))
    try await waitUntil("confirm getContactByKey sent") { await transport.sentData.count == sentBefore + 3 }
    await transport.simulateReceive(makeCompanionPacket(
      publicKey: companion.publicKey,
      flags: ContactFlags.favorite.rawValue,
      name: "Buddy"
    ))
    await addTask.value

    #expect(model.errorMessage == nil)
    let added = try #require(model.contacts.first(where: { $0.id == companion.id }))
    #expect(added.isMyNode)
    #expect(added.isFavorite)
    #expect(model.togglingWatchlistID == nil)

    await model.setWatchlistMembership(added, isMember: false)
    #expect(model.errorMessage == nil)
    let removed = try #require(model.contacts.first(where: { $0.id == companion.id }))
    #expect(!removed.isMyNode)
    #expect(removed.isFavorite)
    #expect(model.togglingWatchlistID == nil)
  }

  private func makeCompanionPacket(publicKey: Data, flags: UInt8, name: String) -> Data {
    var packet = Data([ResponseCode.contact.rawValue])
    packet.append(publicKey)
    packet.append(ContactType.chat.rawValue)
    packet.append(flags)
    packet.append(0)
    packet.append(Data(repeating: 0, count: PathEncoding.maxPathBytes))
    let nameBytes = Array(name.utf8.prefix(31))
    packet.append(contentsOf: nameBytes)
    packet.append(0)
    if nameBytes.count < 31 {
      packet.append(Data(repeating: 0, count: 31 - nameBytes.count))
    }
    packet.append(Data(repeating: 0, count: 16))
    return packet
  }
}
