import Foundation

public extension MessageDTO {
  var meshSeq: MeshSeqContent? {
    MeshSeqCodec.content(from: text)
  }

  var isMeshSeqText: Bool {
    MeshSeqCodec.isMeshSeqText(text)
  }

  var isChannelMeshSeq: Bool {
    channelIndex != nil && MeshSeqCodec.isMeshSeqText(text)
  }

  var isDatagramMeshSeq: Bool {
    guard let channelIndex else { return false }
    if isOutgoing {
      return senderNodeName != nil && (try? MeshSeqCodec.rawPayload(fromText: text)) != nil
    }
    let prefix = "\(DeduplicationKey.channelPrefix)\(channelIndex)-\(DeduplicationKey.channelMeshSeqMarker)-"
    guard deduplicationKey?.hasPrefix(prefix) == true else { return false }
    return (try? MeshSeqCodec.rawPayload(fromText: text)) != nil
  }
}
