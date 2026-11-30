import CoreLocation
import Foundation
import MC1Services

/// Contacts and discovered nodes indexed for Live Map route resolution. Built once
/// per `LiveMapIndexKey`, so each packet resolves by dictionary lookup.
struct LiveMapNodeIndex {
  struct Node: Equatable {
    let publicKey: Data
    let name: String
    let coordinate: CLLocationCoordinate2D?
    /// Tiebreak when no resolved neighbor can choose between candidates.
    let lastAdvertTimestamp: UInt32

    static func == (lhs: Node, rhs: Node) -> Bool {
      lhs.publicKey == rhs.publicKey
        && lhs.name == rhs.name
        && lhs.coordinate?.latitude == rhs.coordinate?.latitude
        && lhs.coordinate?.longitude == rhs.coordinate?.longitude
        && lhs.lastAdvertTimestamp == rhs.lastAdvertTimestamp
    }
  }

  /// A prefix lookup: the located nodes that can be placed, and whether the prefix
  /// names exactly one node among those searched, located or not.
  struct Match {
    let located: [Node]
    let isUnique: Bool
  }

  /// Longest prefix kept as a dictionary key. Longer prefixes filter the 3-byte bucket.
  static let maximumIndexedPrefixLength = 3

  static let empty = LiveMapNodeIndex(contacts: [], discoveredNodes: [])

  private let repeatersByPrefix: [Data: [Node]]
  private let nodesByPrefix: [Data: [Node]]
  private let nodesByPublicKey: [Data: Node]

  /// Contacts win over discovered nodes that share a public key.
  init(contacts: [ContactDTO], discoveredNodes: [DiscoveredNodeDTO]) {
    var nodesByKey: [Data: Node] = [:]
    var allKeys: [Data] = []
    var repeaterKeys: [Data] = []

    func add(_ node: some RepeaterResolvable, isRepeater: Bool) {
      guard nodesByKey[node.publicKey] == nil else { return }
      nodesByKey[node.publicKey] = Node(
        publicKey: node.publicKey,
        name: node.resolvableName,
        coordinate: node.hasLocation
          ? CLLocationCoordinate2D(latitude: node.latitude, longitude: node.longitude)
          : nil,
        lastAdvertTimestamp: node.lastAdvertTimestamp
      )
      allKeys.append(node.publicKey)
      if isRepeater {
        repeaterKeys.append(node.publicKey)
      }
    }

    for contact in contacts {
      add(contact, isRepeater: contact.type == .repeater)
    }
    for node in discoveredNodes {
      add(node, isRepeater: node.nodeType == .repeater)
    }

    nodesByPublicKey = nodesByKey
    repeatersByPrefix = Self.bucket(repeaterKeys.compactMap { nodesByKey[$0] })
    nodesByPrefix = Self.bucket(allKeys.compactMap { nodesByKey[$0] })
  }

  /// Repeaters only: companion, room, and sensor nodes do not forward by default.
  func repeaters(matching prefix: Data) -> Match {
    Self.match(prefix, in: repeatersByPrefix)
  }

  /// Every node kind, for a Direct Message's sender prefix: repeaters send them too, as CLI replies.
  func nodes(matching prefix: Data) -> Match {
    Self.match(prefix, in: nodesByPrefix)
  }

  func node(publicKey: Data) -> Node? {
    nodesByPublicKey[publicKey]
  }

  private static func bucket(_ nodes: [Node]) -> [Data: [Node]] {
    var buckets: [Data: [Node]] = [:]
    for node in nodes {
      let longest = min(maximumIndexedPrefixLength, node.publicKey.count)
      guard longest > 0 else { continue }
      for length in 1...longest {
        buckets[node.publicKey.prefix(length), default: []].append(node)
      }
    }
    return buckets
  }

  private static func match(_ prefix: Data, in buckets: [Data: [Node]]) -> Match {
    guard !prefix.isEmpty else { return Match(located: [], isUnique: false) }
    let key = prefix.prefix(maximumIndexedPrefixLength)
    var nodes = buckets[key] ?? []
    if prefix.count > maximumIndexedPrefixLength {
      nodes = nodes.filter { $0.publicKey.starts(with: prefix) }
    }
    return Match(located: nodes.filter { $0.coordinate != nil }, isUnique: nodes.count == 1)
  }
}
