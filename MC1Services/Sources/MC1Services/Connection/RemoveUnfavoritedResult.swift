import Foundation

/// Result of removing unfavorited nodes from the device
public struct RemoveUnfavoritedResult: Sendable {
  public let removed: Int
  public let total: Int
  public let deferredCount: Int

  public init(removed: Int, total: Int, deferredCount: Int = 0) {
    self.removed = removed
    self.total = total
    self.deferredCount = deferredCount
  }
}
