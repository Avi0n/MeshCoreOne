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
    guard isChannelMeshSeq, let channelIndex else { return false }
    if isOutgoing { return senderNodeName != nil }
    guard senderTimestamp == 0 else { return false }
    let groupTextKey = DeduplicationKey.contentBased(
      contactID: nil,
      channelIndex: channelIndex,
      senderNodeName: senderNodeName,
      timestamp: 0,
      content: text
    )
    return deduplicationKey != groupTextKey
  }
}
