import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("LiveMapRepeaterPins")
struct LiveMapRepeaterPinsTests {
  @Test
  func `only located repeaters get a dot`() {
    let repeater = LiveMapFixtures.contact(0x10, 0x01, "R", latitude: 40.0)
    let companion = LiveMapFixtures.contact(0x20, 0x01, "C", type: .chat, latitude: 40.1)
    let room = LiveMapFixtures.contact(0x21, 0x01, "Room", type: .room, latitude: 40.2)
    let unlocated = LiveMapFixtures.contact(0x30, 0x01, "U", latitude: 0, longitude: 0)
    let discovered = LiveMapFixtures.discovered(0x40, 0x01, "D", latitude: 41.0, longitude: -121.0)

    let pins = LiveMapRepeaterPins(contacts: [repeater, companion, room, unlocated], discoveredNodes: [discovered])

    #expect(pins.pins.map(\.selection.id) == [repeater.id, discovered.id])
    #expect(pins.pins.last?.coordinate.latitude == 41.0)
    #expect(pins.pins.last?.coordinate.longitude == -121.0)
  }

  @Test
  func `a contact wins over a discovered node with the same key`() {
    let contact = LiveMapFixtures.contact(0x10, 0x01, "Contact", latitude: 40.0)
    let discovered = LiveMapFixtures.discovered(0x10, 0x01, "Discovered", latitude: 41.0, longitude: -121.0)

    let pins = LiveMapRepeaterPins(contacts: [contact], discoveredNodes: [discovered])

    #expect(pins.pins.count == 1)
    #expect(pins.selection(id: contact.id) == .contact(contact))
    #expect(pins.selection(id: discovered.id) == nil)
  }
}
