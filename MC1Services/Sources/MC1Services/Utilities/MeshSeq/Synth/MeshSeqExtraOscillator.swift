import Foundation

public struct MeshSeqExtraOscillator: Sendable, Equatable {
  public let ratio: Float
  public let level: Float
  public let detuneCents: Float

  public init(ratio: Float, level: Float, detuneCents: Float) {
    self.ratio = ratio
    self.level = level
    self.detuneCents = detuneCents
  }
}
