import Foundation

public struct ParsedMeshSeqMessage: Sendable, Hashable {
  public let proseText: String
  public let contents: [MeshSeqContent]

  public var isPureSequenceMessage: Bool {
    proseText.isEmpty && !contents.isEmpty
  }

  public init(proseText: String, contents: [MeshSeqContent]) {
    self.proseText = proseText
    self.contents = contents
  }
}
