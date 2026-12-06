import CoreLocation
import MapKit

enum MapCameraFit {
  enum AnchorMode {
    case none
    case soft(CLLocationCoordinate2D, includeInRegion: Bool)
    case pinned(CLLocationCoordinate2D)
  }

  struct Result {
    let region: MKCoordinateRegion
    let fullRegion: MKCoordinateRegion
    let inlierCoordinates: [CLLocationCoordinate2D]
    let excludedCount: Int

    var hasExcludedOutliers: Bool {
      excludedCount > 0
    }
  }

  private static let earthRadiusMeters = 6_371_008.8
  static let minimumInlierRadiusMeters: CLLocationDistance = 200_000
  static let maximumMeshRadiusMeters: CLLocationDistance = 500_000
  private static let clusterRadiusMeters: CLLocationDistance = 200_000
  private static let madMultiplier = 4.0
  private static let exactPairwiseLimit = 500
  private static let minimumClusterSize = 2
  private static let minimumAnchorlessCountForOutliers = 3
  private static let defaultPaddingMultiplier = 1.5
  private static let degreesToRadians = Double.pi / 180.0

  static func deduplicated(
    _ coordinates: [CLLocationCoordinate2D],
    excluding anchor: CLLocationCoordinate2D? = nil
  ) -> [CLLocationCoordinate2D] {
    var seen = Set<CoordinateKey>()
    if let anchor, CLLocationCoordinate2DIsValid(anchor) {
      seen.insert(CoordinateKey(anchor))
    }

    var result: [CLLocationCoordinate2D] = []
    result.reserveCapacity(coordinates.count)
    for coordinate in coordinates where CLLocationCoordinate2DIsValid(coordinate) {
      if seen.insert(CoordinateKey(coordinate)).inserted {
        result.append(coordinate)
      }
    }
    return result
  }

  static func fit(
    _ coordinates: [CLLocationCoordinate2D],
    anchor: AnchorMode = .none,
    paddingMultiplier: Double = defaultPaddingMultiplier
  ) -> Result? {
    let valid = coordinates.filter(CLLocationCoordinate2DIsValid)
    let resolvedAnchor = resolveAnchor(anchor)

    if valid.isEmpty {
      guard let anchor = resolvedAnchor, anchor.includeInRegion,
            let region = [anchor.coordinate].boundingRegion(paddingMultiplier: paddingMultiplier) else {
        return nil
      }
      return Result(region: region, fullRegion: region, inlierCoordinates: [anchor.coordinate], excludedCount: 0)
    }

    let fullInput = if let anchor = resolvedAnchor, anchor.includeInRegion {
      valid + [anchor.coordinate]
    } else {
      valid
    }
    guard let fullRegion = fullInput.boundingRegion(paddingMultiplier: paddingMultiplier) else { return nil }

    let vectors = valid.map(UnitVector.init)
    let resolution = resolveInliers(valid: valid, vectors: vectors, anchor: resolvedAnchor)

    guard let region = resolution.regionCoordinates.boundingRegion(paddingMultiplier: paddingMultiplier) else {
      return nil
    }
    return Result(
      region: region,
      fullRegion: fullRegion,
      inlierCoordinates: resolution.regionCoordinates,
      excludedCount: resolution.excludedCount
    )
  }

  // MARK: - Anchor & Cluster Resolution

  private struct ResolvedAnchor {
    let coordinate: CLLocationCoordinate2D
    let vector: UnitVector
    let isPinned: Bool
    let includeInRegion: Bool
  }

  private struct InlierResolution {
    let regionCoordinates: [CLLocationCoordinate2D]
    let excludedCount: Int
  }

  private static func resolveAnchor(_ anchor: AnchorMode) -> ResolvedAnchor? {
    switch anchor {
    case .none:
      return nil
    case let .soft(coordinate, includeInRegion):
      guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
      return ResolvedAnchor(
        coordinate: coordinate,
        vector: UnitVector(coordinate),
        isPinned: false,
        includeInRegion: includeInRegion
      )
    case let .pinned(coordinate):
      guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
      return ResolvedAnchor(
        coordinate: coordinate,
        vector: UnitVector(coordinate),
        isPinned: true,
        includeInRegion: true
      )
    }
  }

  private static func resolveInliers(
    valid: [CLLocationCoordinate2D],
    vectors: [UnitVector],
    anchor: ResolvedAnchor?
  ) -> InlierResolution {
    if let anchor {
      if anchor.isPinned {
        let inliers = classifyInliers(valid: valid, vectors: vectors, center: anchor.vector)
        return InlierResolution(
          regionCoordinates: inliers + [anchor.coordinate],
          excludedCount: valid.count - inliers.count
        )
      }

      let maxMeshChordSq = UnitVector.chordSquaredThreshold(forMeters: maximumMeshRadiusMeters)
      let hasNearbyNode = vectors.contains { anchor.vector.chordSquared(to: $0) <= maxMeshChordSq }
      if hasNearbyNode {
        let inliers = classifyInliers(valid: valid, vectors: vectors, center: anchor.vector)
        let regionCoords = anchor.includeInRegion ? inliers + [anchor.coordinate] : inliers
        return InlierResolution(regionCoordinates: regionCoords, excludedCount: valid.count - inliers.count)
      }

      if let remoteClusterCenter = dominantClusterCenter(vectors: vectors) {
        let inliers = classifyInliers(valid: valid, vectors: vectors, center: remoteClusterCenter)
        return InlierResolution(regionCoordinates: inliers, excludedCount: valid.count - inliers.count)
      }

      if anchor.includeInRegion {
        return InlierResolution(regionCoordinates: [anchor.coordinate], excludedCount: valid.count)
      }
      return InlierResolution(regionCoordinates: valid, excludedCount: 0)
    }

    guard valid.count >= minimumAnchorlessCountForOutliers,
          let clusterCenter = dominantClusterCenter(vectors: vectors) else {
      return InlierResolution(regionCoordinates: valid, excludedCount: 0)
    }
    let inliers = classifyInliers(valid: valid, vectors: vectors, center: clusterCenter)
    return InlierResolution(regionCoordinates: inliers, excludedCount: valid.count - inliers.count)
  }

  private static func dominantClusterCenter(vectors: [UnitVector]) -> UnitVector? {
    guard vectors.count >= minimumClusterSize else { return nil }

    let candidateIndices: [Int]
    if vectors.count <= exactPairwiseLimit {
      candidateIndices = Array(vectors.indices)
    } else {
      let step = Double(vectors.count) / Double(exactPairwiseLimit)
      candidateIndices = (0..<exactPairwiseLimit).map { min(vectors.count - 1, Int(Double($0) * step)) }
    }

    let thresholdSq = UnitVector.chordSquaredThreshold(forMeters: clusterRadiusMeters)
    var bestIndex: Int?
    var bestCount = 0
    var bestSumSq = Double.infinity

    for candidateIndex in candidateIndices {
      let center = vectors[candidateIndex]
      var count = 0
      var sumSq = 0.0
      for other in vectors {
        let chordSq = center.chordSquared(to: other)
        if chordSq <= thresholdSq {
          count += 1
          sumSq += chordSq
        }
      }
      let isBetter = count > bestCount || (count == bestCount && sumSq < bestSumSq)
      if isBetter {
        bestCount = count
        bestSumSq = sumSq
        bestIndex = candidateIndex
      }
    }

    guard bestCount >= minimumClusterSize, let bestIndex else { return nil }
    return vectors[bestIndex]
  }

  private static func classifyInliers(
    valid: [CLLocationCoordinate2D],
    vectors: [UnitVector],
    center: UnitVector
  ) -> [CLLocationCoordinate2D] {
    let distances = vectors.map { center.distanceMeters(to: $0) }
    let stageOne = distances.filter { $0 <= maximumMeshRadiusMeters }
    guard !stageOne.isEmpty else { return [] }

    let medianDistance = median(stageOne)
    let mad = median(stageOne.map { abs($0 - medianDistance) })
    let cutoff = min(
      maximumMeshRadiusMeters,
      max(minimumInlierRadiusMeters, medianDistance + madMultiplier * mad)
    )

    var inliers: [CLLocationCoordinate2D] = []
    inliers.reserveCapacity(valid.count)
    for (coordinate, distance) in zip(valid, distances) where distance <= cutoff {
      inliers.append(coordinate)
    }
    return inliers
  }

  private static func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    let mid = sorted.count / 2
    if sorted.count.isMultiple(of: 2) {
      return (sorted[mid - 1] + sorted[mid]) / 2.0
    }
    return sorted[mid]
  }

  // MARK: - Private Helpers

  private struct CoordinateKey: Hashable {
    let latBits: UInt64
    let lonBits: UInt64

    init(_ coordinate: CLLocationCoordinate2D) {
      // Collapse -0.0 and +0.0 to the same key.
      latBits = (coordinate.latitude == 0 ? 0.0 : coordinate.latitude).bitPattern
      lonBits = (coordinate.longitude == 0 ? 0.0 : coordinate.longitude).bitPattern
    }
  }

  private struct UnitVector {
    let x: Double
    let y: Double
    let z: Double

    init(_ coordinate: CLLocationCoordinate2D) {
      let latRad = coordinate.latitude * MapCameraFit.degreesToRadians
      let lonRad = coordinate.longitude * MapCameraFit.degreesToRadians
      let cosLat = cos(latRad)
      x = cosLat * cos(lonRad)
      y = cosLat * sin(lonRad)
      z = sin(latRad)
    }

    func chordSquared(to other: UnitVector) -> Double {
      let dx = x - other.x
      let dy = y - other.y
      let dz = z - other.z
      return dx * dx + dy * dy + dz * dz
    }

    func distanceMeters(to other: UnitVector) -> CLLocationDistance {
      let chord = sqrt(max(0, chordSquared(to: other)))
      return 2.0 * MapCameraFit.earthRadiusMeters * asin(min(1.0, chord / 2.0))
    }

    static func chordSquaredThreshold(forMeters meters: CLLocationDistance) -> Double {
      let halfAngle = min(.pi, max(0, meters / MapCameraFit.earthRadiusMeters)) / 2.0
      let chord = 2.0 * sin(halfAngle)
      return chord * chord
    }
  }
}
