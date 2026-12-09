import Foundation
import MeshCore

public enum MeshSeqTransport: Sendable {
  /// Registered MeshCore channel app data type for MeshSeq.
  public static let applicationDataType: UInt16 = 0x0180
  public static let formatByte: UInt8 = MeshSeqCodec.formatByte
  public static let sendTimeByteCount = 4
  public static let maximumSenderNameBytes = 64
  private static let formatFamilyMask: UInt8 = 0xF0
  private static let formatFamily: UInt8 = 0x40
  private static let revisionMask: UInt8 = 0x0F
  private static let revisionShift = 4

  public static func encode(text: String, senderName: String, sendTime: UInt32) throws -> Data {
    let raw = try MeshSeqCodec.validatedRawPayload(fromText: text)
    return try encode(rawPayload: raw, senderName: senderName, sendTime: sendTime)
  }

  public static func encode(rawPayload: Data, senderName: String, sendTime: UInt32) throws -> Data {
    guard !rawPayload.isEmpty else { throw MeshSeqCodecError.damaged }
    let name = MeshSeqTextCleaner.cleanName(senderName)
    return ChannelAppDataEnvelope.encode(
      appPayload: applicationPayload(body: rawPayload, sendTime: sendTime),
      senderName: name
    )
  }

  /// Base91-only group-datagram data field for stored row identity without LZ decoding.
  /// The name is written as stored so a rebuilt field matches the received packet.
  public static func dataField(text: String, senderName: String, sendTime: UInt32) throws -> Data {
    try ChannelAppDataEnvelope.encode(
      appPayload: applicationPayload(body: MeshSeqCodec.rawPayload(fromText: text), sendTime: sendTime),
      senderName: senderName
    )
  }

  public static func decode(_ datagram: ChannelDatagram) -> (senderName: String, text: String, sendTime: UInt32)? {
    guard datagram.dataType == applicationDataType,
          datagram.data.count <= ChannelAppDataEnvelope.maximumReceiveChannelDataBytes,
          let unwrapped = ChannelAppDataEnvelope.decode(datagram.data),
          unwrapped.senderName.utf8.count <= maximumSenderNameBytes,
          let parsed = parsedAppPayload(unwrapped.appPayload),
          (try? MeshSeqV4Decoder.decode(
            payload: parsed.body,
            maxTotalExpandedEvents: MeshSeqV4Decoder.defaultSynchronousEventCap
          )) != nil else {
      return nil
    }
    return (
      senderName: unwrapped.senderName,
      text: MeshSeqCodec.textPrefix + Base91.encode(parsed.body),
      sendTime: parsed.sendTime
    )
  }

  static func applicationPayload(body: Data, sendTime: UInt32) -> Data {
    var payload = Data(capacity: 1 + sendTimeByteCount + body.count)
    payload.append(formatByte)
    var time = sendTime.littleEndian
    withUnsafeBytes(of: &time) { payload.append(contentsOf: $0) }
    payload.append(body)
    return payload
  }

  private static func parsedAppPayload(_ appPayload: Data) -> (sendTime: UInt32, body: Data)? {
    guard let format = appPayload.first, (format & formatFamilyMask) == formatFamily else { return nil }
    guard appPayload.count > 1 + sendTimeByteCount else { return nil }
    let timeBytes = appPayload.dropFirst().prefix(sendTimeByteCount)
    let body = Data(appPayload.dropFirst(1 + sendTimeByteCount))
    guard let revision = body.first, (format & revisionMask) == (revision >> revisionShift) else { return nil }
    var sendTime = UInt32(0)
    _ = withUnsafeMutableBytes(of: &sendTime) { dest in
      timeBytes.copyBytes(to: dest)
    }
    return (sendTime.littleEndian, body)
  }
}
