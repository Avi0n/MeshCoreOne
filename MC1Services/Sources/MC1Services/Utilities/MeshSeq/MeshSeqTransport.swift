import Foundation
import MeshCore

public enum MeshSeqTransport: Sendable {
  /// Registered MeshCore channel app data type for MeshSeq.
  public static let applicationDataType: UInt16 = 0x0180
  public static let formatByte: UInt8 = MeshSeqCodec.formatByte

  public static func encode(text: String, senderName: String) throws -> Data {
    let raw = try MeshSeqCodec.validatedRawPayload(fromText: text)
    let appPayload = Data([formatByte]) + raw
    return ChannelAppDataEnvelope.encode(appPayload: appPayload, senderName: senderName)
  }

  /// Base91-only group-datagram data field for stored row identity without LZ decoding.
  public static func dataField(text: String, senderName: String) throws -> Data {
    try ChannelAppDataEnvelope.encode(appPayload: MeshSeqCodec.appPayload(fromText: text), senderName: senderName)
  }

  public static func decode(_ datagram: ChannelDatagram) -> (senderName: String, text: String)? {
    guard datagram.dataType == applicationDataType,
          datagram.data.count <= ChannelAppDataEnvelope.maximumReceiveChannelDataBytes,
          let unwrapped = ChannelAppDataEnvelope.decode(datagram.data),
          unwrapped.appPayload.first == formatByte else {
      return nil
    }
    let rawPayload = Data(unwrapped.appPayload.dropFirst())
    guard !rawPayload.isEmpty,
          (try? MeshSeqV4Decoder.decode(
            payload: rawPayload,
            maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
          )) != nil,
          let text = try? MeshSeqCodec.text(fromAppPayload: unwrapped.appPayload) else {
      return nil
    }
    return (senderName: unwrapped.senderName, text: text)
  }
}
