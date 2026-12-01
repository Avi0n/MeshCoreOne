import CoreLocation
import CryptoKit
import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("LiveMapRouteResolver")
struct LiveMapRouteResolverTests {
  // MARK: - Hop Resolution

  @Test
  func `a 1-byte collision is resolved by the neighbor, not by distance to the user`() {
    let anchor = contact(0x10, 0x01, "Anchor", latitude: 40.0)
    let nearAnchor = contact(0x20, 0x01, "Near anchor", latitude: 40.1)
    let nearRadio = contact(0x20, 0x02, "Near radio", latitude: 40.95)
    let index = LiveMapNodeIndex(contacts: [anchor, nearAnchor, nearRadio], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: floodEntry(path: [0x10, 0x20]),
      index: index,
      radioLocation: coordinate(41.0)
    )

    #expect(route.hops.map(\.name) == ["Anchor", "Near anchor"])
    #expect(route.hops.map(\.confidence) == [.exact, .fallback])
  }

  @Test
  func `the backward pass fills a hop the forward pass could not`() {
    let near = contact(0x20, 0x01, "Near", latitude: 40.45)
    let far = contact(0x20, 0x02, "Far", latitude: 41.5, advertTimestamp: 999)
    let unique = contact(0x30, 0x01, "Unique", latitude: 40.5)
    let index = LiveMapNodeIndex(contacts: [near, far, unique], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x20, 0x30]), index: index, radioLocation: nil)

    #expect(route.hops.first?.name == "Near")
  }

  @Test
  func `a hop far from both resolved neighbors is implausible`() {
    let index = LiveMapNodeIndex(contacts: [
      contact(0x10, 0x01, "A", latitude: 40.0),
      contact(0x20, 0x01, "B", latitude: 45.0),
      contact(0x30, 0x01, "C", latitude: 40.1),
    ], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: floodEntry(path: [0x10, 0x20, 0x30]),
      index: index,
      radioLocation: coordinate(40.2)
    )

    #expect(route.hops.map(\.confidence) == [.exact, .implausible, .exact])
    #expect(route.segments.filter(\.isUncertain).count == 2)
  }

  @Test
  func `an unlocated hop is unresolved and not placed`() {
    let index = LiveMapNodeIndex(contacts: [contact(0x10, 0x01, "No fix", latitude: 0, longitude: 0)], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x10]), index: index, radioLocation: coordinate(40))

    #expect(route.hops.first?.confidence == .unresolved)
    #expect(route.hops.first?.coordinate == nil)
    #expect(route.segments.isEmpty)
  }

  @Test
  func `a located and an unlocated repeater sharing a prefix place the located one as a fallback`() {
    let index = LiveMapNodeIndex(
      contacts: [contact(0x10, 0x01, "Located", latitude: 40.0)],
      discoveredNodes: [discovered(0x10, 0x02, "Unlocated", latitude: 0, longitude: 0)]
    )

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x10]), index: index, radioLocation: coordinate(40.1))

    #expect(route.hops.first?.name == "Located")
    #expect(route.hops.first?.confidence == .fallback)
  }

  @Test
  func `a chat contact sharing a repeater prefix does not take the hop`() {
    let repeater = contact(0x10, 0x01, "Repeater", latitude: 40.0)
    let chat = contact(0x10, 0x02, "Chat", type: .chat, latitude: 40.99)
    let index = LiveMapNodeIndex(contacts: [repeater, chat], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x10]), index: index, radioLocation: coordinate(41.0))

    #expect(route.hops.first?.name == "Repeater")
    #expect(route.hops.first?.confidence == .exact)
  }

  // MARK: - Framing

  @Test
  func `a group text has no origin`() {
    let index = LiveMapNodeIndex(contacts: [contact(0x10, 0x01, "A", latitude: 40.0)], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: floodEntry(payloadType: .groupText, path: [0x10]),
      index: index,
      radioLocation: coordinate(40.1)
    )

    #expect(route.origin == nil)
    #expect(route.segments.map(\.kind) == [.heard])
    #expect(route.segments.first?.from.latitude == 40.0)
  }

  @Test
  func `a direct entry that is not a trace draws nothing`() {
    let index = LiveMapNodeIndex(contacts: [contact(0x10, 0x01, "A", latitude: 40.0)], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: entry(routeType: .direct, payloadType: .textMessage, path: [0x10], payload: Data([0x01, 0x02, 0x03])),
      index: index,
      radioLocation: coordinate(40.1)
    )

    #expect(route.segments.isEmpty)
    #expect(route.hops.isEmpty)
    #expect(route.arrival?.latitude == 40.1)
  }

  @Test
  func `a direct trace ends heard at this radio and runs ahead from the last reached target`() {
    let targetA = contact(0x10, 0x01, "A", latitude: 40.0, longitude: -120.0)
    let targetB = contact(0x20, 0x01, "B", latitude: 40.0, longitude: -119.8)
    let index = LiveMapNodeIndex(contacts: [targetA, targetB], discoveredNodes: [])
    var payload = Data(repeating: 0, count: Self.traceHeaderSize)
    payload.append(contentsOf: [0x10, 0x20])
    let radio = CLLocationCoordinate2D(latitude: 40.1, longitude: -119.9)

    let route = LiveMapRouteResolver.route(
      for: entry(routeType: .direct, payloadType: .trace, path: [0x28], payload: payload),
      index: index,
      radioLocation: radio
    )

    #expect(route.segments.map(\.kind) == [.heard, .ahead])
    let heard = route.segments[0]
    #expect(heard.from.longitude == -120.0)
    #expect(heard.to.latitude == radio.latitude)
    let ahead = route.segments[1]
    #expect(ahead.from.longitude == -120.0)
    #expect(ahead.to.longitude == -119.8)
    #expect(!route.segments.contains { $0.from.latitude == radio.latitude && $0.to.longitude == -119.8 })
    #expect(route.hops.map(\.isAhead) == [false, true])
  }

  // MARK: - Adverts

  @Test
  func `a zero-hop advert with a verifying signature draws its origin to this radio`() {
    let key = Curve25519.Signing.PrivateKey()
    let advertiser = contact(publicKey: key.publicKey.rawRepresentation, "Advertiser", type: .chat, latitude: 40.0)
    let index = LiveMapNodeIndex(contacts: [advertiser], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: entry(routeType: .direct, payloadType: .advert, path: [], payload: signedAdvert(key)),
      index: index,
      radioLocation: coordinate(40.1)
    )

    #expect(route.origin?.name == "Advertiser")
    #expect(route.origin?.confidence == .exact)
    #expect(route.segments.count == 1)
    #expect(route.segments.first?.kind == .heard)
    #expect(route.segments.first?.from.latitude == 40.0)
  }

  @Test
  func `an advert whose signature fails is uncertain and not an anchor`() {
    let key = Curve25519.Signing.PrivateKey()
    let advertiser = contact(publicKey: key.publicKey.rawRepresentation, "Advertiser", type: .chat, latitude: 40.0)
    let nearAdvertiser = contact(0x20, 0x01, "Near advertiser", latitude: 40.05, advertTimestamp: 1)
    let recent = contact(0x20, 0x02, "Recent", latitude: 42.0, advertTimestamp: 999)
    let index = LiveMapNodeIndex(contacts: [advertiser, nearAdvertiser, recent], discoveredNodes: [])
    var tampered = signedAdvert(key)
    tampered[tampered.count - 1] ^= 0xFF

    let forged = LiveMapRouteResolver.route(
      for: entry(routeType: .flood, payloadType: .advert, path: [0x20], payload: tampered),
      index: index,
      radioLocation: nil
    )
    let genuine = LiveMapRouteResolver.route(
      for: entry(routeType: .flood, payloadType: .advert, path: [0x20], payload: signedAdvert(key)),
      index: index,
      radioLocation: nil
    )

    #expect(forged.origin?.confidence == .fallback)
    #expect(forged.hops.first?.name == "Recent")
    #expect(genuine.hops.first?.name == "Near advertiser")
  }

  // MARK: - Direct Message Sender

  @Test
  func `a Direct Message sender prefix shared with a repeater is only a best guess`() {
    let repeater = contact(0x10, 0x01, "Repeater", latitude: 40.0)
    let senderRepeater = contact(0x55, 0x01, "Repeater sharing sender prefix", latitude: 40.2)
    let sender = contact(0x55, 0x02, "Sender", type: .chat, latitude: 39.9)
    let index = LiveMapNodeIndex(contacts: [repeater, senderRepeater, sender], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: entry(routeType: .flood, payloadType: .textMessage, path: [0x10], payload: Data([0x99, 0x55, 0x00, 0x00])),
      index: index,
      radioLocation: coordinate(40.1)
    )

    #expect(route.origin?.confidence == .fallback)
    #expect(route.segments.map(\.kind) == [.travelled, .heard])
  }

  @Test
  func `a repeater can send a Direct Message`() {
    let hop = contact(0x10, 0x01, "Hop", latitude: 40.0)
    let sender = contact(0x55, 0x01, "Repeater replying", latitude: 39.9)
    let index = LiveMapNodeIndex(contacts: [hop, sender], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(
      for: entry(routeType: .flood, payloadType: .textMessage, path: [0x10], payload: Data([0x99, 0x55, 0x00, 0x00])),
      index: index,
      radioLocation: coordinate(40.1)
    )

    #expect(route.origin?.name == "Repeater replying")
    #expect(route.origin?.confidence == .exact)
  }

  @Test
  func `the detail names an ambiguous hop as the resolver chose it`() throws {
    let index = LiveMapNodeIndex(contacts: [
      contact(0x10, 0x01, "Near", latitude: 40.0),
      contact(0x10, 0x02, "Far", latitude: 45.0),
    ], discoveredNodes: [])
    let route = LiveMapRouteResolver.route(
      for: floodEntry(path: [0x10]),
      index: index,
      radioLocation: coordinate(40.1)
    )
    let labels = RxLogHopLabels(localPublicKeyPrefix: nil, nodeNames: [:])
    let hop = try #require(route.hops.first)

    #expect(LiveMapPacketText.hopName(hop, labels: labels) == "Near")
    #expect(hop.confidence == .fallback)
  }

  @Test
  func `group text subtitle shows channel and channel sender name`() {
    let entry = LiveMapFixtures.entry(
      routeType: .flood,
      payloadType: .groupText,
      path: [0x10],
      payload: Data([0x00, 0x00]),
      channelName: "#mesh",
      decodedText: "Alice: hello world"
    )
    let route = LiveMapRoute(origin: nil, hops: [], arrival: nil, segments: [])
    let labels = RxLogHopLabels(localPublicKeyPrefix: nil, nodeNames: [:])

    #expect(LiveMapPacketText.subtitle(for: entry, route: route, labels: labels) == "#mesh · Alice")
  }

  @Test
  func `direct message subtitle and next hop detail resolve unique contact names from index`() {
    let alice = contact(0xA1, 0x01, "Alice", type: .chat, latitude: 40.0)
    let bob = contact(0xB2, 0x01, "Bob", type: .chat, latitude: 40.1)
    let relay = contact(0xC3, 0x01, "Relay", type: .repeater, latitude: 40.2)
    let index = LiveMapNodeIndex(contacts: [alice, bob, relay], discoveredNodes: [])
    let entry = LiveMapFixtures.entry(
      routeType: .direct,
      payloadType: .textMessage,
      path: [0xC3],
      payload: Data([0xB2, 0xA1])
    )
    let route = LiveMapRouteResolver.route(for: entry, index: index, radioLocation: nil)
    let labels = RxLogHopLabels(localPublicKeyPrefix: nil, nodeNames: index.uniqueNodeNames)

    #expect(LiveMapPacketText.subtitle(for: entry, route: route, labels: labels) == "Alice → Bob")
    #expect(LiveMapPacketText.detail(for: entry, route: route, labels: labels).contains("Relay"))
  }

  @Test
  func `direct message subtitle and next hop detail fall back to hex when prefixes collide`() {
    let index = LiveMapNodeIndex(contacts: [
      contact(0xA1, 0x01, "Alice 1", type: .chat, latitude: 40.0),
      contact(0xA1, 0x02, "Alice 2", type: .chat, latitude: 40.1),
      contact(0xB2, 0x01, "Bob 1", type: .chat, latitude: 40.2),
      contact(0xB2, 0x02, "Bob 2", type: .chat, latitude: 40.3),
      contact(0xC3, 0x01, "Relay 1", type: .repeater, latitude: 40.4),
      contact(0xC3, 0x02, "Relay 2", type: .repeater, latitude: 40.5),
    ], discoveredNodes: [])
    let entry = LiveMapFixtures.entry(
      routeType: .direct,
      payloadType: .textMessage,
      path: [0xC3],
      payload: Data([0xB2, 0xA1])
    )
    let route = LiveMapRouteResolver.route(for: entry, index: index, radioLocation: nil)
    let labels = RxLogHopLabels(localPublicKeyPrefix: nil, nodeNames: index.uniqueNodeNames)
    let subtitle = LiveMapPacketText.subtitle(for: entry, route: route, labels: labels)
    let detail = LiveMapPacketText.detail(for: entry, route: route, labels: labels)

    #expect(subtitle == "A1 → B2")
    #expect(detail.contains("C3"))
    #expect(!detail.contains("Relay 1"))
    #expect(!detail.contains("Relay 2"))
  }

  // MARK: - Unknown Radio Location

  @Test
  func `without a radio location single-candidate hops are placed and nothing arrives`() {
    let index = LiveMapNodeIndex(contacts: [
      contact(0x10, 0x01, "A", latitude: 40.0),
      contact(0x20, 0x01, "B", latitude: 40.1),
    ], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x10, 0x20]), index: index, radioLocation: nil)

    #expect(route.hops.allSatisfy { $0.coordinate != nil })
    #expect(route.arrival == nil)
    #expect(route.segments.map(\.kind) == [.travelled])
  }

  @Test
  func `without a radio location an ambiguous last hop resolves from its neighbor alone`() {
    let index = LiveMapNodeIndex(contacts: [
      contact(0x10, 0x01, "A", latitude: 40.0),
      contact(0x20, 0x01, "Near A", latitude: 40.1),
      contact(0x20, 0x02, "Recent far", latitude: 43.0, advertTimestamp: 999),
    ], discoveredNodes: [])

    let route = LiveMapRouteResolver.route(for: floodEntry(path: [0x10, 0x20]), index: index, radioLocation: nil)

    #expect(route.hops.last?.name == "Near A")
  }

  // MARK: - Fixtures

  private static let traceHeaderSize = LiveMapFixtures.traceHeaderSize

  private func coordinate(_ latitude: Double, _ longitude: Double = -120.0) -> CLLocationCoordinate2D {
    LiveMapFixtures.coordinate(latitude, longitude)
  }

  private func floodEntry(payloadType: PayloadType = .groupText, path: [UInt8]) -> RxLogEntryDTO {
    LiveMapFixtures.floodEntry(payloadType: payloadType, path: path)
  }

  private func entry(routeType: RouteType, payloadType: PayloadType, path: [UInt8], payload: Data) -> RxLogEntryDTO {
    LiveMapFixtures.entry(routeType: routeType, payloadType: payloadType, path: path, payload: payload)
  }

  private func signedAdvert(_ key: Curve25519.Signing.PrivateKey) -> Data {
    LiveMapFixtures.signedAdvert(key)
  }

  private func contact(
    _ first: UInt8,
    _ second: UInt8,
    _ name: String,
    type: ContactType = .repeater,
    latitude: Double,
    longitude: Double = -120.0,
    advertTimestamp: UInt32 = 0
  ) -> ContactDTO {
    LiveMapFixtures.contact(
      first, second, name, type: type, latitude: latitude, longitude: longitude, advertTimestamp: advertTimestamp
    )
  }

  private func contact(
    publicKey: Data,
    _ name: String,
    type: ContactType = .repeater,
    latitude: Double
  ) -> ContactDTO {
    LiveMapFixtures.contact(publicKey: publicKey, name, type: type, latitude: latitude)
  }

  private func discovered(_ first: UInt8, _ second: UInt8, _ name: String, latitude: Double, longitude: Double) -> DiscoveredNodeDTO {
    LiveMapFixtures.discovered(first, second, name, latitude: latitude, longitude: longitude)
  }
}
