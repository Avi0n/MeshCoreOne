import Foundation

public struct MeshSeqTokenMatch: Sendable {
  public let range: Range<String.Index>
  public let canonicalText: String
  public let rawPayload: Data
  public let song: MeshSeqSong

  public init(
    range: Range<String.Index>,
    canonicalText: String,
    rawPayload: Data,
    song: MeshSeqSong
  ) {
    self.range = range
    self.canonicalText = canonicalText
    self.rawPayload = rawPayload
    self.song = song
  }

  public func makeSummary() -> MeshSeqSummary {
    MeshSeqV4Decoder.makeSummary(
      song: song,
      payloadByteCount: rawPayload.count,
      canonicalText: canonicalText
    )
  }
}
