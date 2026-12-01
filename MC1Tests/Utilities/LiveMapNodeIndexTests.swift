import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("LiveMapNodeIndex")
struct LiveMapNodeIndexTests {
  @Test
  func `only located repeaters get a dot`() {
    let repeater = LiveMapFixtures.contact(0x10, 0x01, "R", latitude: 40.0)
    let companion = LiveMapFixtures.contact(0x20, 0x01, "C", type: .chat, latitude: 40.1)
    let room = LiveMapFixtures.contact(0x21, 0x01, "Room", type: .room, latitude: 40.2)
    let unlocated = LiveMapFixtures.contact(0x30, 0x01, "U", latitude: 0, longitude: 0)
    let discovered = LiveMapFixtures.discovered(0x40, 0x01, "D", latitude: 41.0, longitude: -121.0)

    let index = LiveMapNodeIndex(contacts: [repeater, companion, room, unlocated], discoveredNodes: [discovered])

    #expect(index.repeaterPins.map(\.selection.id) == [repeater.id, discovered.id])
    #expect(index.repeaterPins.last?.coordinate.latitude == 41.0)
    #expect(index.repeaterPins.last?.coordinate.longitude == -121.0)
  }

  @Test
  func `a contact wins over a discovered node with the same key`() {
    let contact = LiveMapFixtures.contact(0x10, 0x01, "Contact", latitude: 40.0)
    let discovered = LiveMapFixtures.discovered(0x10, 0x01, "Discovered", latitude: 41.0, longitude: -121.0)

    let index = LiveMapNodeIndex(contacts: [contact], discoveredNodes: [discovered])

    #expect(index.repeaterPins.count == 1)
    #expect(index.repeaterSelection(id: contact.id) == .contact(contact))
    #expect(index.repeaterSelection(id: discovered.id) == nil)
  }

  @Test
  func `unique node names omit colliding 1-byte prefixes and keep unique 2-byte prefixes`() {
    let alice = LiveMapFixtures.contact(0x10, 0x01, "Alice", type: .chat, latitude: 40.0)
    let bob = LiveMapFixtures.contact(0x10, 0x02, "Bob", type: .chat, latitude: 40.1)
    let carol = LiveMapFixtures.contact(0x20, 0x01, "Carol", type: .repeater, latitude: 40.2)

    let index = LiveMapNodeIndex(contacts: [alice, bob, carol], discoveredNodes: [])

    #expect(index.uniqueNodeNames[Data([0x10])] == nil)
    #expect(index.uniqueNodeNames[Data([0x10, 0x01])] == "Alice")
    #expect(index.uniqueNodeNames[Data([0x10, 0x02])] == "Bob")
    #expect(index.uniqueNodeNames[Data([0x20])] == "Carol")
  }
}
