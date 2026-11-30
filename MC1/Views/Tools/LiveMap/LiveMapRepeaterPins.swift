import CoreLocation
import Foundation
import MC1Services

/// The located repeaters the Live Map draws as dots: the same nodes `LiveMapNodeIndex`
/// routes through, so a dot sits at every repeater a streak can bend at.
struct LiveMapRepeaterPins {
  struct Pin {
    let selection: MapCalloutSelection
    let coordinate: CLLocationCoordinate2D
  }

  static let empty = LiveMapRepeaterPins(contacts: [], discoveredNodes: [])

  let pins: [Pin]
  private let selectionsByID: [UUID: MapCalloutSelection]

  /// Contacts win over discovered nodes that share a public key, matching `LiveMapNodeIndex`.
  init(contacts: [ContactDTO], discoveredNodes: [DiscoveredNodeDTO]) {
    var seenKeys: Set<Data> = []
    var pins: [Pin] = []

    func add(_ node: some RepeaterResolvable, as selection: MapCalloutSelection) {
      guard seenKeys.insert(node.publicKey).inserted, node.hasLocation else { return }
      pins.append(Pin(
        selection: selection,
        coordinate: CLLocationCoordinate2D(latitude: node.latitude, longitude: node.longitude)
      ))
    }

    for contact in contacts where contact.type == .repeater {
      add(contact, as: .contact(contact))
    }
    for node in discoveredNodes where node.nodeType == .repeater {
      add(node, as: .discovered(node))
    }

    self.pins = pins
    selectionsByID = Dictionary(pins.map { ($0.selection.id, $0.selection) }, uniquingKeysWith: { first, _ in first })
  }

  func selection(id: UUID) -> MapCalloutSelection? {
    selectionsByID[id]
  }
}
