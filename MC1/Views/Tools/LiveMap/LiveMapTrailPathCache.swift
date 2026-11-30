import CoreLocation
import SwiftUI

/// Projected trail paths for one projection version, so trails are not re-projected every frame.
@MainActor
final class LiveMapTrailPathCache {
  struct Paths {
    let solid: Path
    let dashed: Path
  }

  /// A route re-resolved after an index rebuild or radio move keeps its signature but not its
  /// geometry, so each entry remembers the route it was projected from.
  private struct Entry {
    let route: LiveMapRoute
    let paths: Paths
  }

  private var version = -1
  private var entries: [LiveMapAnimationScheduler.RouteSignature: Entry] = [:]

  func paths(
    for trail: LiveMapAnimationScheduler.Trail,
    version: Int,
    project: (CLLocationCoordinate2D) -> CGPoint?
  ) -> Paths {
    if version != self.version {
      self.version = version
      entries.removeAll()
    }
    let signature = LiveMapAnimationScheduler.RouteSignature(trail.route)
    if let cached = entries[signature], cached.route == trail.route {
      return cached.paths
    }
    var solid = Path()
    var dashed = Path()
    for segment in trail.route.segments {
      guard let from = project(segment.from), let to = project(segment.to) else { continue }
      if segment.isDashed {
        dashed.move(to: from)
        dashed.addLine(to: to)
      } else {
        solid.move(to: from)
        solid.addLine(to: to)
      }
    }
    let result = Paths(solid: solid, dashed: dashed)
    entries[signature] = Entry(route: trail.route, paths: result)
    return result
  }
}
