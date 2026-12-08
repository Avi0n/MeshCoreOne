import Foundation
import MeshCore

/// Limits duplicate suppression because image packet nonces have only one byte.
struct MCOImageDatagramDuplicates {
  static let capacity = 128
  static let lifetime: TimeInterval = 60

  private struct Entry {
    let radioID: UUID
    let channelIndex: UInt8
    let dataType: UInt16
    let payload: Data
    let receivedAt: Date
  }

  private var entries: [Entry] = []

  func contains(_ datagram: ChannelDatagram, radioID: UUID, receivedAt: Date) -> Bool {
    entries.contains {
      receivedAt.timeIntervalSince($0.receivedAt) < Self.lifetime &&
        $0.radioID == radioID &&
        $0.channelIndex == datagram.channelIndex &&
        $0.dataType == datagram.dataType &&
        $0.payload == datagram.data
    }
  }

  mutating func admit(_ datagram: ChannelDatagram, radioID: UUID, receivedAt: Date) -> Bool {
    entries.removeAll { receivedAt.timeIntervalSince($0.receivedAt) >= Self.lifetime }
    guard !entries.contains(where: {
      $0.radioID == radioID &&
        $0.channelIndex == datagram.channelIndex &&
        $0.dataType == datagram.dataType &&
        $0.payload == datagram.data
    }) else { return false }
    if entries.count == Self.capacity { entries.removeFirst() }
    entries.append(Entry(
      radioID: radioID,
      channelIndex: datagram.channelIndex,
      dataType: datagram.dataType,
      payload: datagram.data,
      receivedAt: receivedAt
    ))
    return true
  }
}
