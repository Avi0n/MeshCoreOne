import Foundation
@testable import MC1
import MC1Services
import Testing

@Suite("Watchlist directory and readings")
@MainActor
struct WatchlistPresentationTests {
  @Test
  func `the directory button follows raw search and any eligible node on the radio`() throws {
    let radioID = UUID()
    let selfKey = Data(repeating: 0xAA, count: 32)
    let vKey = try #require(VContactIdentity.publicKey(forSelfPublicKey: selfKey))
    let marked = repeater(radioID: radioID, name: "Ada", isMyNode: true)
    let pending = repeater(radioID: radioID, name: "Bea", isMyNode: true)
    let otherRadio = repeater(radioID: UUID(), name: "Cara", isMyNode: true)
    let favorite = repeater(radioID: radioID, name: "Dee", isMyNode: false).with(isFavorite: true)
    let companion = chat(radioID: radioID, name: "Eli", isMyNode: true)
    let vContact = chat(radioID: radioID, publicKey: vKey, name: "CLI", isMyNode: true)
    let sensor = ContactDTO(from: Contact(
      radioID: radioID, publicKey: Data(repeating: 0x99, count: 32), name: "Temp",
      typeRawValue: ContactType.sensor.rawValue, lastHeardTimestamp: 40
    ))
    let unknown = ContactDTO(from: Contact(
      radioID: radioID, publicKey: Data(repeating: 0x88, count: 32), name: "FutureType",
      typeRawValue: 0x7F, lastHeardTimestamp: 40, isMyNode: true
    ))
    let contacts = [marked, pending, otherRadio, favorite, companion, vContact]

    #expect(!WatchlistDirectory.isEligible(unknown, selfPublicKey: selfKey))
    #expect(!WatchlistDirectory.showsButton(
      searchText: "", contacts: [otherRadio, vContact, sensor, unknown], radioID: radioID, selfPublicKey: selfKey,
      pendingRemovalIDs: []
    ))
    let withUnknown = WatchlistDirectory.sections(
      in: [companion, unknown], radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    )
    #expect(withUnknown.repeaters.isEmpty)
    #expect(withUnknown.companions.map(\.id) == [companion.id])

    #expect(WatchlistDirectory.showsButton(
      searchText: "", contacts: contacts, radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    #expect(!WatchlistDirectory.showsButton(
      searchText: " ", contacts: contacts, radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    #expect(!WatchlistDirectory.showsButton(
      searchText: "Ada", contacts: contacts, radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    #expect(WatchlistDirectory.showsButton(
      searchText: "", contacts: contacts, radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: [marked.id, pending.id]
    ))
    #expect(!WatchlistDirectory.showsButton(
      searchText: "", contacts: contacts, radioID: radioID, selfPublicKey: selfKey,
      pendingRemovalIDs: [marked.id, pending.id, favorite.id, companion.id]
    ))
    #expect(WatchlistDirectory.showsButton(
      searchText: "", contacts: [favorite], radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    #expect(WatchlistDirectory.showsButton(
      searchText: "", contacts: [companion, vContact], radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    #expect(!WatchlistDirectory.showsButton(
      searchText: "", contacts: [otherRadio, vContact, sensor], radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: []
    ))
    let sections = WatchlistDirectory.sections(
      in: contacts, radioID: radioID, selfPublicKey: selfKey, pendingRemovalIDs: [pending.id]
    )
    #expect(sections.repeaters.map(\.id) == [marked.id])
    #expect(sections.companions.map(\.id) == [companion.id])
    #expect(sections.allRows.map(\.id) == [marked.id, companion.id])
  }

  @Test
  func `rows sort by display name within separate sections`() {
    let radioID = UUID()
    let ada = repeater(radioID: radioID, name: "Ada", isMyNode: true)
    var bea = repeater(radioID: radioID, name: "Bea", isMyNode: true)
    bea = ContactDTO(from: Contact(
      radioID: radioID, publicKey: bea.publicKey, name: "Bea", typeRawValue: ContactType.repeater.rawValue,
      lastHeardTimestamp: 0, nickname: "Aaron", isMyNode: true
    ))
    let zoe = chat(radioID: radioID, name: "Zoe", isMyNode: true)
    let cal = chat(radioID: radioID, name: "Cal", isMyNode: true)
    let sections = WatchlistDirectory.sections(
      in: [ada, bea, zoe, cal], radioID: radioID, selfPublicKey: nil, pendingRemovalIDs: []
    )
    #expect(sections.repeaters.map(\.name) == ["Bea", "Ada"])
    #expect(sections.companions.map(\.name) == ["Cal", "Zoe"])
  }

  @Test
  func `readings distinguish unchecked zero and unknown values`() throws {
    let radioID = UUID()
    let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let heard: UInt32 = 1_800_000_000
    let unchecked = repeater(radioID: radioID, name: "Ada", isMyNode: true)
    let zero = repeater(radioID: radioID, name: "Bea", firmware: "", heard: heard, preset: .liIon)
    let alkaline = repeater(radioID: radioID, name: "Cara", firmware: "1.2.3", heard: 0, preset: .alkaline)
    let liIon = repeater(radioID: radioID, name: "Dee", firmware: nil, heard: heard, preset: .liIon)
    let empty = WatchlistRefreshCoordinator.BatteryReading(millivolts: 0, savedAt: savedAt)
    let mid = WatchlistRefreshCoordinator.BatteryReading(millivolts: 3300, savedAt: savedAt)

    #expect(WatchlistReading.battery(nil, contact: unchecked) == nil)
    #expect(try #require(WatchlistReading.battery(empty, contact: zero)).hasPrefix("\(volts(0))V ("))
    #expect(try #require(WatchlistReading.battery(mid, contact: alkaline)) != #require(WatchlistReading.battery(mid, contact: liIon)))
    #expect(WatchlistReading.heardTimestamp(zero) == heard)
    #expect(WatchlistReading.heardTimestamp(alkaline) == nil)
  }

  @Test
  func `card lines label each time and omit firmware without a version`() {
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let fiveMinutes: TimeInterval = 300
    let heard = UInt32(now.timeIntervalSince1970 - fiveMinutes)
    let heardText = L10n.Contacts.Contacts.Watchlist.heard(
      RelativeTimestampText.format(date: now.addingTimeInterval(-fiveMinutes), relativeTo: now)
    )
    let versioned = repeater(radioID: radioID, name: "Ada", firmware: "1.18.0", heard: heard, preset: .liIon)
    let unknown = repeater(radioID: radioID, name: "Bea", firmware: "", heard: heard, preset: .liIon)
    let unchecked = repeater(radioID: radioID, name: "Cara", firmware: nil, heard: heard, preset: .liIon)
    let silent = repeater(radioID: radioID, name: "Dee", firmware: "1.18.0", heard: 0, preset: .liIon)
    let reading = WatchlistRefreshCoordinator.BatteryReading(millivolts: 4000, savedAt: now.addingTimeInterval(-fiveMinutes))

    #expect(WatchlistReading.detailLine(versioned, now: now) == L10n.Contacts.Contacts.Watchlist.detailSeparator(
      L10n.Contacts.Contacts.Watchlist.firmwareVersion("1.18.0"), heardText
    ))
    #expect(WatchlistReading.detailLine(unknown, now: now) == heardText)
    #expect(WatchlistReading.detailLine(unchecked, now: now) == heardText)
    #expect(WatchlistReading.detailLine(silent, now: now).hasSuffix(L10n.Contacts.Contacts.Watchlist.notHeard))
    #expect(WatchlistReading.checkedLine(nil, now: now) == L10n.Contacts.Contacts.Watchlist.notChecked)
    #expect(WatchlistReading.checkedLine(reading, now: now) == L10n.Contacts.Contacts.Watchlist.checked(
      RelativeTimestampText.format(date: reading.savedAt, relativeTo: now)
    ))
  }

  @Test
  func `favorite locks for repeaters and companions in Watchlist and hides V-contact and unknown footers`() {
    let lockText = L10n.Localizable.Error.ContactService.removeFromWatchlistBeforeUnfavorite
    let addText = L10n.Contacts.Contacts.Watchlist.addMarksFavorite
    typealias Explanation = WatchlistFavoriteExplanation
    let unknown = ContactDTO(from: Contact(
      radioID: UUID(), publicKey: Data(repeating: 0x88, count: 32), name: "Future",
      typeRawValue: 0x7F, lastHeardTimestamp: 40, isFavorite: true, isMyNode: true
    ))

    #expect(Explanation.locksFavorite(supportsWatchlist: true, isMyNode: true, isFavorite: true))
    #expect(!Explanation.locksFavorite(supportsWatchlist: true, isMyNode: true, isFavorite: true, isVContact: true))
    #expect(!Explanation.locksFavorite(supportsWatchlist: true, isMyNode: true, isFavorite: false))
    #expect(!Explanation.locksFavorite(supportsWatchlist: true, isMyNode: false, isFavorite: true))
    #expect(!Explanation.locksFavorite(supportsWatchlist: false, isMyNode: true, isFavorite: true))
    #expect(!Explanation.locksFavorite(
      supportsWatchlist: unknown.supportsWatchlist, isMyNode: unknown.isMyNode, isFavorite: unknown.isFavorite
    ))

    #expect(Explanation.actionsFooter(supportsWatchlist: true, isMyNode: true, isFavorite: true) == lockText)
    #expect(Explanation.actionsFooter(supportsWatchlist: true, isMyNode: false, isFavorite: false) == addText)
    #expect(Explanation.actionsFooter(supportsWatchlist: true, isMyNode: false, isFavorite: true) == addText)
    #expect(Explanation.actionsFooter(
      supportsWatchlist: true, isMyNode: false, isFavorite: false, isVContact: true
    ) == nil)
    #expect(Explanation.actionsFooter(supportsWatchlist: false, isMyNode: false, isFavorite: false) == nil)
    #expect(Explanation.actionsFooter(
      supportsWatchlist: unknown.supportsWatchlist, isMyNode: false, isFavorite: false
    ) == nil)
    #expect(Explanation.text(supportsWatchlist: true, isMyNode: true, isFavorite: true) == lockText)
    #expect(Explanation.text(supportsWatchlist: true, isMyNode: true, isFavorite: true, isVContact: true) == nil)
    #expect(Explanation.text(supportsWatchlist: true, isMyNode: true, isFavorite: false) == nil)
    #expect(Explanation.text(supportsWatchlist: true, isMyNode: false, isFavorite: true) == nil)
    #expect(Explanation.text(supportsWatchlist: false, isMyNode: true, isFavorite: true) == nil)
    #expect(WatchlistReading.phaseText(.fetchingTelemetry) == L10n.Contacts.Contacts.Watchlist.phaseFetchingTelemetry)
  }

  @Test
  func `path and countdown helpers format route states and expiry`() {
    let radioID = UUID()
    let flood = ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data(repeating: 0x11, count: ProtocolLimits.publicKeySize),
      name: "Flood",
      typeRawValue: ContactType.repeater.rawValue,
      outPathLength: PacketBuilder.floodPathSentinel,
      lastHeardTimestamp: 0
    ))
    let directZero = ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data(repeating: 0x12, count: ProtocolLimits.publicKeySize),
      name: "Direct",
      typeRawValue: ContactType.repeater.rawValue,
      outPathLength: 0,
      lastHeardTimestamp: 0
    ))
    let multiHop = ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data(repeating: 0x13, count: ProtocolLimits.publicKeySize),
      name: "Hops",
      typeRawValue: ContactType.repeater.rawValue,
      outPathLength: 2,
      outPath: Data([0xA3, 0x7F]),
      lastHeardTimestamp: 0
    ))

    #expect(WatchlistReading.pathText(flood) == L10n.Contacts.Contacts.Route.flood)
    #expect(WatchlistReading.pathAccessibilityLabel(flood) == L10n.Contacts.Contacts.Detail.routeFlood)
    #expect(WatchlistReading.pathText(directZero) == L10n.Contacts.Contacts.Route.direct)
    #expect(WatchlistReading.pathAccessibilityLabel(directZero) == L10n.Contacts.Contacts.Detail.routeDirect)
    #expect(WatchlistReading.pathText(multiHop) == multiHop.pathString)
    #expect(WatchlistReading.pathAccessibilityLabel(multiHop) == L10n.Contacts.Contacts.Detail.routePrefix(multiHop.pathString))

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(WatchlistReading.remainingSeconds(until: now.addingTimeInterval(4.2), at: now) == 5)
    #expect(WatchlistReading.remainingSeconds(until: now, at: now) == nil)
    #expect(WatchlistReading.remainingSeconds(until: now.addingTimeInterval(-1), at: now) == nil)
  }

  private func chat(
    radioID: UUID,
    publicKey: Data = Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
    name: String = "Chat",
    isMyNode: Bool = false
  ) -> ContactDTO {
    ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: publicKey,
      name: name,
      typeRawValue: ContactType.chat.rawValue,
      lastHeardTimestamp: 40,
      isMyNode: isMyNode
    ))
  }

  private func volts(_ millivolts: Int) -> String {
    (Double(millivolts) / 1000).formatted(.number.precision(.fractionLength(3)))
  }

  private func repeater(
    radioID: UUID,
    name: String,
    firmware: String?,
    heard: UInt32,
    preset: OCVPreset
  ) -> ContactDTO {
    ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
      name: name,
      typeRawValue: ContactType.repeater.rawValue,
      lastHeardTimestamp: heard,
      ocvPreset: preset.rawValue,
      isMyNode: true,
      myNodeFirmwareVersion: firmware
    ))
  }

  private func repeater(radioID: UUID, name: String, isMyNode: Bool) -> ContactDTO {
    ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
      name: name,
      typeRawValue: ContactType.repeater.rawValue,
      lastHeardTimestamp: 40,
      isMyNode: isMyNode
    ))
  }
}
