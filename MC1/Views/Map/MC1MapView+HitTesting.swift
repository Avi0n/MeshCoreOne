import CoreGraphics
import Foundation
import MapLibre

extension MC1MapView.Coordinator {
  /// Half the 44 pt minimum target.
  static let hitTargetRadius: CGFloat = 22

  static func hitTargetRect(around point: CGPoint) -> CGRect {
    CGRect(
      x: point.x - hitTargetRadius,
      y: point.y - hitTargetRadius,
      width: hitTargetRadius * 2,
      height: hitTargetRadius * 2
    )
  }

  /// The nearest point within the hit radius whose sprite is too small to hit directly.
  func nearestExpandedTargetPoint(to tap: CGPoint) -> MapPoint? {
    let features = mapView.visibleFeatures(
      in: Self.hitTargetRect(around: tap),
      styleLayerIdentifiers: [MapLayerID.unclusteredIcons, MapLayerID.fixedIcons]
    )
    let ids = Set(features.compactMap { ($0.attribute(forKey: "pointId") as? String).flatMap(UUID.init(uuidString:)) })
    guard !ids.isEmpty else { return nil }
    let candidates = currentPoints.compactMap { point -> (point: MapPoint, distance: CGFloat)? in
      guard point.pinStyle.usesExpandedHitTarget, ids.contains(point.id) else { return nil }
      let position = mapView.convert(point.coordinate, toPointTo: mapView)
      let distance = hypot(position.x - tap.x, position.y - tap.y)
      return distance <= Self.hitTargetRadius ? (point, distance) : nil
    }
    return candidates.min { $0.distance < $1.distance }?.point
  }

  /// The top-most line passing within the hit radius of `tap`.
  func tappedLine(at tap: CGPoint) -> MapLine? {
    let features = mapView.visibleFeatures(
      in: Self.hitTargetRect(around: tap),
      styleLayerIdentifiers: MapLayerID.allLineLayers
    )
    for feature in features {
      if let id = feature.attribute(forKey: "lineId") as? String,
         let line = currentLines.first(where: { $0.id == id }) {
        return line
      }
    }
    return nil
  }
}
