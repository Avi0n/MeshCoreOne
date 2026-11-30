import CoreLocation
import Foundation
import MC1Services

/// Resolves an RX Log entry to the route the Live Map draws. Pure: the same entry,
/// index, and radio location always give the same route.
enum LiveMapRouteResolver {
  /// A hop farther than this from both resolved neighbors is flagged, since LoRa links rarely span it.
  static let implausibleHopDistanceMeters: CLLocationDistance = 200_000

  static func route(
    for entry: RxLogEntryDTO,
    index: LiveMapNodeIndex,
    radioLocation: CLLocationCoordinate2D?
  ) -> LiveMapRoute {
    switch RxLogPathFraming(entry: entry) {
    case .remaining:
      LiveMapRoute(origin: nil, hops: [], arrival: radioLocation, segments: [])
    case .traversed:
      traversedRoute(for: entry, index: index, radioLocation: radioLocation)
    case .trace:
      traceRoute(for: entry, index: index, radioLocation: radioLocation)
    }
  }

  // MARK: - Framings

  private static func traversedRoute(
    for entry: RxLogEntryDTO,
    index: LiveMapNodeIndex,
    radioLocation: CLLocationCoordinate2D?
  ) -> LiveMapRoute {
    let advertOrigin = entry.payloadType == .advert ? advertOrigin(for: entry, index: index) : nil
    let leadingAnchor = advertOrigin?.confidence == .exact ? advertOrigin?.coordinate : nil

    let hops = resolveHops(
      entry.pathHopHashes,
      index: index,
      leadingAnchor: leadingAnchor,
      trailingAnchor: radioLocation,
      isAhead: false
    )

    let origin = advertOrigin ?? (entry.payloadType == .textMessage
      ? senderOrigin(for: entry, index: index, nearestTo: hops.first(where: { $0.coordinate != nil })?.coordinate)
      : nil)

    var segments = chainSegments(origin: origin, hops: hops, indices: Array(hops.indices), kind: .travelled)
    if let radioLocation, let last = lastPlaced(origin: origin, hops: hops, indices: Array(hops.indices)) {
      segments.append(LiveMapRoute.Segment(
        kind: .heard,
        from: last.coordinate,
        to: radioLocation,
        isUncertain: last.isUncertain || last.skippedUnplaced,
        fromHopIndex: last.hopIndex,
        toHopIndex: nil
      ))
    }
    return LiveMapRoute(origin: origin, hops: hops, arrival: radioLocation, segments: segments)
  }

  /// Trace targets split at `hopCount`. This radio heard the last reached target, but
  /// may be an overhearer rather than the next target, so it ends only the `heard` segment.
  private static func traceRoute(
    for entry: RxLogEntryDTO,
    index: LiveMapNodeIndex,
    radioLocation: CLLocationCoordinate2D?
  ) -> LiveMapRoute {
    let targets = entry.traceTargetHashes ?? []
    let reachedCount = min(entry.hopCount, targets.count)

    let reached = resolveHops(
      Array(targets.prefix(reachedCount)),
      index: index,
      leadingAnchor: nil,
      trailingAnchor: radioLocation,
      isAhead: false
    )
    let lastReachedCoordinate = reached.last?.coordinate
    let ahead = resolveHops(
      Array(targets.dropFirst(reachedCount)),
      index: index,
      leadingAnchor: lastReachedCoordinate,
      trailingAnchor: nil,
      isAhead: true
    )
    let hops = reached + ahead
    let reachedIndices = Array(reached.indices)

    var segments = chainSegments(origin: nil, hops: hops, indices: reachedIndices, kind: .travelled)
    if let radioLocation, let last = lastPlaced(origin: nil, hops: hops, indices: reachedIndices) {
      segments.append(LiveMapRoute.Segment(
        kind: .heard,
        from: last.coordinate,
        to: radioLocation,
        isUncertain: last.isUncertain || last.skippedUnplaced,
        fromHopIndex: last.hopIndex,
        toHopIndex: nil
      ))
    }
    // The ahead chain starts at the last reached target, the one that transmitted.
    let aheadIndices = (reached.isEmpty ? [] : [reached.count - 1]) + Array(reached.count..<hops.count)
    segments += chainSegments(origin: nil, hops: hops, indices: aheadIndices, kind: .ahead)

    return LiveMapRoute(origin: nil, hops: hops, arrival: radioLocation, segments: segments)
  }

  // MARK: - Origins

  private static func advertOrigin(for entry: RxLogEntryDTO, index: LiveMapNodeIndex) -> LiveMapRoute.Origin? {
    guard let key = entry.advertPublicKey,
          let node = index.node(publicKey: key),
          let coordinate = node.coordinate else { return nil }
    let verified = LiveMapAdvertSignature.isValid(advertPayload: entry.packetPayload)
    return LiveMapRoute.Origin(name: node.name, coordinate: coordinate, confidence: verified ? .exact : .fallback)
  }

  /// A Direct Message's 1-byte sender prefix, matched over every node kind.
  private static func senderOrigin(
    for entry: RxLogEntryDTO,
    index: LiveMapNodeIndex,
    nearestTo reference: CLLocationCoordinate2D?
  ) -> LiveMapRoute.Origin? {
    guard let prefix = entry.senderPrefix else { return nil }
    let match = index.nodes(matching: prefix)
    guard let node = pick(from: match.located, nearestTo: reference),
          let coordinate = node.coordinate else { return nil }
    return LiveMapRoute.Origin(
      name: node.name,
      coordinate: coordinate,
      confidence: match.isUnique ? .exact : .fallback
    )
  }

  // MARK: - Hop Resolution

  private struct Slot {
    let hash: Data
    let match: LiveMapNodeIndex.Match
    var chosen: LiveMapNodeIndex.Node?
  }

  /// A forward pass places each ambiguous hop nearest the previous resolved point; a backward
  /// pass fills the rest from the next one. Single-candidate hops and both ends are anchors.
  private static func resolveHops(
    _ hashes: [Data],
    index: LiveMapNodeIndex,
    leadingAnchor: CLLocationCoordinate2D?,
    trailingAnchor: CLLocationCoordinate2D?,
    isAhead: Bool
  ) -> [LiveMapRoute.Hop] {
    var slots = hashes.map { hash in
      let match = index.repeaters(matching: hash)
      return Slot(hash: hash, match: match, chosen: match.located.count == 1 ? match.located.first : nil)
    }

    var previous = leadingAnchor
    for position in slots.indices {
      if slots[position].chosen == nil, slots[position].match.located.count > 1, let previous {
        slots[position].chosen = nearest(slots[position].match.located, to: previous)
      }
      if let coordinate = slots[position].chosen?.coordinate {
        previous = coordinate
      }
    }

    var next = trailingAnchor
    for position in slots.indices.reversed() {
      if slots[position].chosen == nil, slots[position].match.located.count > 1, let next {
        slots[position].chosen = nearest(slots[position].match.located, to: next)
      }
      if let coordinate = slots[position].chosen?.coordinate {
        next = coordinate
      }
    }

    for position in slots.indices where slots[position].chosen == nil {
      slots[position].chosen = pick(from: slots[position].match.located, nearestTo: nil)
    }

    return slots.indices.map { position in
      let slot = slots[position]
      let confidence: LiveMapRoute.Confidence
      if let coordinate = slot.chosen?.coordinate {
        let neighbors = [
          slots[..<position].last(where: { $0.chosen != nil })?.chosen?.coordinate ?? leadingAnchor,
          slots[(position + 1)...].first(where: { $0.chosen != nil })?.chosen?.coordinate ?? trailingAnchor,
        ].compactMap(\.self)
        if neighbors.count == 2, neighbors.allSatisfy({ distance(coordinate, $0) > implausibleHopDistanceMeters }) {
          confidence = .implausible
        } else {
          confidence = slot.match.isUnique ? .exact : .fallback
        }
      } else {
        confidence = .unresolved
      }
      return LiveMapRoute.Hop(
        hash: slot.hash,
        publicKey: slot.chosen?.publicKey,
        name: slot.chosen?.name,
        coordinate: slot.chosen?.coordinate,
        confidence: confidence,
        candidateCount: slot.match.located.count,
        isAhead: isAhead
      )
    }
  }

  private static func nearest(
    _ nodes: [LiveMapNodeIndex.Node],
    to reference: CLLocationCoordinate2D
  ) -> LiveMapNodeIndex.Node? {
    nodes.min { lhs, rhs in
      distance(lhs.coordinate ?? reference, reference) < distance(rhs.coordinate ?? reference, reference)
    }
  }

  /// Nearest the reference when there is one, otherwise the most recently advertised.
  private static func pick(
    from nodes: [LiveMapNodeIndex.Node],
    nearestTo reference: CLLocationCoordinate2D?
  ) -> LiveMapNodeIndex.Node? {
    if let reference {
      return nearest(nodes, to: reference)
    }
    return nodes.max { $0.lastAdvertTimestamp < $1.lastAdvertTimestamp }
  }

  private static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> CLLocationDistance {
    CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
      .distance(from: CLLocation(latitude: rhs.latitude, longitude: rhs.longitude))
  }

  // MARK: - Segments

  private struct PlacedPoint {
    let coordinate: CLLocationCoordinate2D
    let hopIndex: Int?
    let isUncertain: Bool
    /// An unplaced hop lies between this point and the next one.
    var skippedUnplaced: Bool
  }

  private static func placedPoints(
    origin: LiveMapRoute.Origin?,
    hops: [LiveMapRoute.Hop],
    indices: [Int]
  ) -> [PlacedPoint] {
    var points: [PlacedPoint] = []
    if let origin {
      points.append(PlacedPoint(
        coordinate: origin.coordinate,
        hopIndex: nil,
        isUncertain: origin.confidence.isUncertain,
        skippedUnplaced: false
      ))
    }
    for hopIndex in indices {
      let hop = hops[hopIndex]
      if let coordinate = hop.coordinate {
        points.append(PlacedPoint(
          coordinate: coordinate,
          hopIndex: hopIndex,
          isUncertain: hop.confidence.isUncertain,
          skippedUnplaced: false
        ))
      } else if !points.isEmpty {
        points[points.count - 1].skippedUnplaced = true
      }
    }
    return points
  }

  private static func chainSegments(
    origin: LiveMapRoute.Origin?,
    hops: [LiveMapRoute.Hop],
    indices: [Int],
    kind: LiveMapRoute.Segment.Kind
  ) -> [LiveMapRoute.Segment] {
    let points = placedPoints(origin: origin, hops: hops, indices: indices)
    return zip(points, points.dropFirst()).map { from, to in
      LiveMapRoute.Segment(
        kind: kind,
        from: from.coordinate,
        to: to.coordinate,
        isUncertain: from.isUncertain || to.isUncertain || from.skippedUnplaced,
        fromHopIndex: from.hopIndex,
        toHopIndex: to.hopIndex
      )
    }
  }

  /// The last placed point of a chain, which transmitted what this radio heard.
  private static func lastPlaced(
    origin: LiveMapRoute.Origin?,
    hops: [LiveMapRoute.Hop],
    indices: [Int]
  ) -> PlacedPoint? {
    var points = placedPoints(origin: origin, hops: hops, indices: indices)
    guard var last = points.popLast() else { return nil }
    // An unplaced final hop means the real transmitter is somewhere unknown.
    if let finalIndex = indices.last, hops[finalIndex].coordinate == nil {
      last.skippedUnplaced = true
    }
    return last
  }
}
