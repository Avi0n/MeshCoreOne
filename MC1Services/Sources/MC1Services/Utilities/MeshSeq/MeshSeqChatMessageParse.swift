import Foundation

public struct MeshSeqChatMessageParse: Sendable {
  public let matches: [MeshSeqTokenMatch]
  public let proseText: String

  public var isPureSequenceMessage: Bool {
    proseText.isEmpty && !matches.isEmpty
  }

  public init(matches: [MeshSeqTokenMatch], proseText: String) {
    self.matches = matches
    self.proseText = proseText
  }

  public func makeParsedMessage() -> ParsedMeshSeqMessage {
    ParsedMeshSeqMessage(
      proseText: proseText,
      contents: matches.map { .sequence($0.makeSummary()) }
    )
  }
}
