import CoreLocation
import MapKit

enum MapCameraFit {
  enum AnchorMode {
    case none
    case soft(CLLocationCoordinate2D, includeInRegion: Bool)
    case pinned(CLLocationCoordinate2D)
  }

  enum Scope {
    case mesh
    case directNeighbor

    var maxRadiusMeters: CLLocationDistance {
      switch self {
      case .mesh:
        MapCameraFit.meshRadiusMeters
      case .directNeighbor:
        MapCameraFit.directNeighborRadiusMeters
      }
    }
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
  static let meshRadiusMeters: CLLocationDistance = 2_000_000
  static let directNeighborRadiusMeters: CLLocationDistance = 500_000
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
    scope: Scope = .mesh,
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
    let resolution = resolveInliers(
      valid: valid,
      vectors: vectors,
      anchor: resolvedAnchor,
      maxRadiusMeters: scope.maxRadiusMeters
    )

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
    anchor: ResolvedAnchor?,
    maxRadiusMeters: CLLocationDistance
  ) -> InlierResolution {
    let thresholdSq = UnitVector.chordSquaredThreshold(forMeters: maxRadiusMeters)

    if let anchor {
      if anchor.isPinned {
        let inliers = filterWithinThreshold(valid: valid, vectors: vectors, center: anchor.vector, thresholdSq: thresholdSq)
        return InlierResolution(
          regionCoordinates: inliers + [anchor.coordinate],
          excludedCount: valid.count - inliers.count
        )
      }

      let inliers = filterWithinThreshold(valid: valid, vectors: vectors, center: anchor.vector, thresholdSq: thresholdSq)
      if !inliers.isEmpty {
        let regionCoords = anchor.includeInRegion ? inliers + [anchor.coordinate] : inliers
        return InlierResolution(regionCoordinates: regionCoords, excludedCount: valid.count - inliers.count)
      }

      if let remoteClusterCenter = dominantClusterCenter(vectors: vectors, thresholdSq: thresholdSq) {
        let clusterInliers = filterWithinThreshold(
          valid: valid,
          vectors: vectors,
          center: remoteClusterCenter,
          thresholdSq: thresholdSq
        )
        return InlierResolution(regionCoordinates: clusterInliers, excludedCount: valid.count - clusterInliers.count)
      }

      if anchor.includeInRegion {
        return InlierResolution(regionCoordinates: [anchor.coordinate], excludedCount: valid.count)
      }
      return InlierResolution(regionCoordinates: valid, excludedCount: 0)
    }

    guard valid.count >= minimumAnchorlessCountForOutliers,
          let clusterCenter = dominantClusterCenter(vectors: vectors, thresholdSq: thresholdSq) else {
      return InlierResolution(regionCoordinates: valid, excludedCount: 0)
    }
    let inliers = filterWithinThreshold(valid: valid, vectors: vectors, center: clusterCenter, thresholdSq: thresholdSq)
    return InlierResolution(regionCoordinates: inliers, excludedCount: valid.count - inliers.count)
  }

  private static func dominantClusterCenter(vectors: [UnitVector], thresholdSq: Double) -> UnitVector? {
    guard vectors.count >= minimumClusterSize else { return nil }

    let candidateIndices: [Int]
    if vectors.count <= exactPairwiseLimit {
      candidateIndices = Array(vectors.indices)
    } else {
      let step = Double(vectors.count) / Double(exactPairwiseLimit)
      candidateIndices = (0..<exactPairwiseLimit).map { min(vectors.count - 1, Int(Double($0) * step)) }
    }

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

  private static func filterWithinThreshold(
    valid: [CLLocationCoordinate2D],
    vectors: [UnitVector],
    center: UnitVector,
    thresholdSq: Double
  ) -> [CLLocationCoordinate2D] {
    var inliers: [CLLocationCoordinate2D] = []
    inliers.reserveCapacity(valid.count)
    for (coordinate, vector) in zip(valid, vectors) where center.chordSquared(to: vector) <= thresholdSq {
      inliers.append(coordinate)
    }
    return inliers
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

    static func chordSquaredThreshold(forMeters meters: CLLocationDistance) -> Double {
      let halfAngle = min(.pi, max(0, meters / MapCameraFit.earthRadiusMeters)) / 2.0
      let chord = 2.0 * sin(halfAngle)
      return chord * chord
    }
  }
}
