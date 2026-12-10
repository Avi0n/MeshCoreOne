import Foundation
import MeshCore

/// Route and region metadata copied onto a message when its canonical path is adopted.
public struct IncomingCanonicalContext: Sendable, Equatable {
  public let routeType: RouteType?
  public let regionScope: String?
  public let regionScopeMatches: [String]

  public init(
    routeType: RouteType?,
    regionScope: String?,
    regionScopeMatches: [String]
  ) {
    self.routeType = routeType
    self.regionScope = regionScope
    self.regionScopeMatches = regionScopeMatches
  }
}
