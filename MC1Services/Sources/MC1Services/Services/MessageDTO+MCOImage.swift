import Foundation

public extension MessageDTO {
  var mcoImage: MCOImageContent? {
    MCOImageCodec.content(from: text)
  }

  var isChannelMCOImage: Bool {
    channelIndex != nil && MCOImageCodec.isMCOImageText(text)
  }

  /// A channel MCOimg sent as group data, which has no sender clock. An outgoing row stores `im4:`.
  /// An incoming row stores sender time 0 and a key that is not the group-text key at wire time 0.
  var isDatagramMCOImage: Bool {
    guard isChannelMCOImage, let channelIndex else { return false }
    if isOutgoing { return MCOImageCodec.isChannelDataText(text) }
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

  var isChannelDatagram: Bool {
    isDatagramMCOImage || isDatagramMeshSeq
  }

  var channelDatagramDataType: UInt16? {
    if isDatagramMCOImage { return MCOImageTransport.applicationDataType }
    if isDatagramMeshSeq { return MeshSeqTransport.applicationDataType }
    return nil
  }

  /// False when the row has no send time to show. A meshseq time of 0 stays hidden.
  var hasWireSendTime: Bool {
    if isDatagramMeshSeq { return reactionTimestamp != 0 }
    if isDatagramMCOImage { return isOutgoing }
    return true
  }

  /// The group-datagram data field this row went out or arrived as. Nil for any other row.
  var channelDatagramDataField: Data? {
    if isDatagramMCOImage {
      guard let name = senderNodeName, !name.isEmpty else { return nil }
      return try? MCOImageTransport.dataField(text: text, senderName: name)
    }
    if isDatagramMeshSeq {
      guard let name = senderNodeName else { return nil }
      return try? MeshSeqTransport.dataField(text: text, senderName: name, sendTime: reactionTimestamp)
    }
    return nil
  }

  var datagramDataField: Data? {
    channelDatagramDataField
  }
}
