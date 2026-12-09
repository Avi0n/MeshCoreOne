import Foundation
import MeshCore

public struct DecodedChannelDatagram: Sendable, Equatable {
  public let dataType: UInt16
  public let senderName: String
  public let text: String
  public let sendTime: UInt32?

  public init(dataType: UInt16, senderName: String, text: String, sendTime: UInt32? = nil) {
    self.dataType = dataType
    self.senderName = senderName
    self.text = text
    self.sendTime = sendTime
  }
}

public enum ChannelDatagramRegistry: Sendable {
  public static let supportedDataTypes: Set<UInt16> = [
    MCOImageTransport.applicationDataType,
    MeshSeqTransport.applicationDataType
  ]

  public static func decode(_ datagram: ChannelDatagram) -> DecodedChannelDatagram? {
    switch datagram.dataType {
    case MCOImageTransport.applicationDataType:
      guard let decoded = MCOImageTransport.decode(datagram) else { return nil }
      return DecodedChannelDatagram(
        dataType: datagram.dataType,
        senderName: decoded.senderName,
        text: decoded.text
      )
    case MeshSeqTransport.applicationDataType:
      guard let decoded = MeshSeqTransport.decode(datagram) else { return nil }
      return DecodedChannelDatagram(
        dataType: datagram.dataType,
        senderName: decoded.senderName,
        text: decoded.text,
        sendTime: decoded.sendTime
      )
    default:
      return nil
    }
  }
}
