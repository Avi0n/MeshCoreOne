import Foundation
import MeshCore

public enum ChannelAppDataEnvelope: Sendable {
  public static let maximumChannelDataBytes = PacketBuilder.channelDataMaxPayloadBytes
  public static let maximumReceiveChannelDataBytes = PacketBuilder.channelDataMaxReceiveBytes
  public static let datagramMatchWindowSeconds: UInt32 = 300

  private static let varintPayloadMask: UInt8 = 0x7F
  private static let varintContinuation: UInt8 = 0x80
  private static let varintPayloadBits = 7
  private static let maxVarintBytes = 5

  public static func datagramMatchWindow(around anchor: UInt32) -> ClosedRange<UInt32> {
    let lower = anchor > datagramMatchWindowSeconds ? anchor - datagramMatchWindowSeconds : 0
    let upper = anchor > UInt32.max - datagramMatchWindowSeconds ? UInt32.max : anchor + datagramMatchWindowSeconds
    return lower...upper
  }

  public static func datagramMatchWindow(around date: Date) -> ClosedRange<UInt32> {
    datagramMatchWindow(around: UInt32(clamping: Int64(date.timeIntervalSince1970)))
  }

  public static func datagramReceiveWindow(around anchor: Date) -> ClosedRange<Date> {
    let span = TimeInterval(datagramMatchWindowSeconds)
    return anchor.addingTimeInterval(-span)...anchor.addingTimeInterval(span)
  }

  public static func datagramReceiveWindow(around timestamp: UInt32) -> ClosedRange<Date> {
    datagramReceiveWindow(around: Date(timeIntervalSince1970: TimeInterval(timestamp)))
  }

  public static func encode(appPayload: Data, senderName: String) -> Data {
    let name = Data(senderName.utf8)
    var writer = MCOImageBitWriter()
    writer.varUint(name.count)
    return writer.data + name + appPayload
  }

  public static func framedByteCount(appPayloadByteCount: Int, senderNameByteCount: Int) -> Int {
    let safeName = max(0, senderNameByteCount)
    let safePayload = max(0, appPayloadByteCount)
    var writer = MCOImageBitWriter()
    writer.varUint(safeName)
    let (withName, nameOverflow) = writer.bytes.count.addingReportingOverflow(safeName)
    if nameOverflow { return Int.max }
    let (total, payloadOverflow) = withName.addingReportingOverflow(safePayload)
    return payloadOverflow ? Int.max : total
  }

  public static func decode(_ data: Data) -> (senderName: String, appPayload: Data)? {
    let bytes = Array(data)
    var nameLength = 0
    var cursor = 0
    for index in 0..<maxVarintBytes {
      guard cursor < bytes.count else { return nil }
      let byte = bytes[cursor]
      cursor += 1
      let payload = byte & varintPayloadMask
      nameLength |= Int(payload) << (index * varintPayloadBits)
      guard byte & varintContinuation != 0 else {
        guard index == 0 || payload != 0,
              nameLength < bytes.count - cursor,
              let name = String(bytes: bytes[cursor..<(cursor + nameLength)], encoding: .utf8) else {
          return nil
        }
        cursor += nameLength
        return (senderName: name, appPayload: Data(bytes[cursor...]))
      }
    }
    return nil
  }
}
