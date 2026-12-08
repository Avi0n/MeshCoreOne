import Foundation
import MeshCore

/// Reads the sender name and stored MCOimg text without decoding the pixels.
public enum MCOImageTransport {
  public static let applicationDataType: UInt16 = 0x0120
  public static let imageSubtype: UInt8 = 0x01
  private static let subtypeShift: UInt8 = 4
  private static let varintPayloadMask: UInt8 = 0x7F
  private static let varintContinuation: UInt8 = 0x80
  private static let varintPayloadBits = 7
  private static let maxVarintBytes = 5

  /// A datagram has no clock, so two copies with the same data field are one picture only
  /// within this many seconds of each other. Flood repeats land well inside it; a later
  /// identical drawing is a new picture.
  public static let datagramMatchWindowSeconds: UInt32 = ChannelAppDataEnvelope.datagramMatchWindowSeconds

  /// Unix seconds within `datagramMatchWindowSeconds` either side of `anchor`, clamped to `UInt32`.
  public static func datagramMatchWindow(around anchor: UInt32) -> ClosedRange<UInt32> {
    ChannelAppDataEnvelope.datagramMatchWindow(around: anchor)
  }

  public static func datagramMatchWindow(around date: Date) -> ClosedRange<UInt32> {
    ChannelAppDataEnvelope.datagramMatchWindow(around: date)
  }

  /// RX receive times within `datagramMatchWindowSeconds` either side of `anchor`.
  public static func datagramReceiveWindow(around anchor: Date) -> ClosedRange<Date> {
    ChannelAppDataEnvelope.datagramReceiveWindow(around: anchor)
  }

  /// RX receive times within the window of a row's `timestamp` (Unix seconds).
  public static func datagramReceiveWindow(around timestamp: UInt32) -> ClosedRange<Date> {
    ChannelAppDataEnvelope.datagramReceiveWindow(around: timestamp)
  }

  public static func encode(text: String, senderName: String) throws -> Data {
    try ChannelAppDataEnvelope.encode(appPayload: MCOImageCodec.channelAppPayload(fromText: text), senderName: senderName)
  }

  /// The group-datagram `data` field for a stored row: varint name framing plus the stored app payload.
  /// Transmit still uses `encode`, which upgrades a v3 payload before it goes on the air.
  public static func dataField(text: String, senderName: String) throws -> Data {
    try ChannelAppDataEnvelope.encode(appPayload: MCOImageCodec.appPayload(fromText: text), senderName: senderName)
  }

  public static func framedByteCount(appPayloadByteCount: Int, senderNameByteCount: Int) -> Int {
    ChannelAppDataEnvelope.framedByteCount(
      appPayloadByteCount: appPayloadByteCount,
      senderNameByteCount: senderNameByteCount
    )
  }

  public static func decode(_ datagram: ChannelDatagram) -> (senderName: String, text: String)? {
    guard datagram.dataType == applicationDataType,
          datagram.data.count <= ChannelAppDataEnvelope.maximumReceiveChannelDataBytes,
          let unwrapped = ChannelAppDataEnvelope.decode(datagram.data),
          let firstByte = unwrapped.appPayload.first,
          firstByte >> subtypeShift == imageSubtype,
          let text = try? MCOImageCodec.text(fromAppPayload: unwrapped.appPayload) else {
      return nil
    }
    return (senderName: unwrapped.senderName, text: text)
  }
}
