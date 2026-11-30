import Foundation
import MC1Services

/// One packet in the feed: every arrival sharing a `packetHash`, heard through
/// different repeaters. Arrivals are first heard first.
struct LiveMapPacket: Identifiable, Equatable {
  let packetHash: String
  let arrivals: [RxLogEntryDTO]

  var id: String {
    packetHash
  }

  /// The first arrival, which names the packet in the feed.
  var representative: RxLogEntryDTO {
    arrivals[0]
  }

  var latestReceivedAt: Date {
    arrivals.last?.receivedAt ?? representative.receivedAt
  }

  var repeatCount: Int {
    arrivals.count
  }

  /// Groups newest-first arrivals into packets, newest packet first.
  static func group(_ newestFirst: [RxLogEntryDTO]) -> [LiveMapPacket] {
    var order: [String] = []
    var byHash: [String: [RxLogEntryDTO]] = [:]
    for entry in newestFirst {
      if byHash[entry.packetHash] == nil {
        order.append(entry.packetHash)
      }
      byHash[entry.packetHash, default: []].append(entry)
    }
    return order.compactMap { hash in
      byHash[hash].map { LiveMapPacket(packetHash: hash, arrivals: $0.reversed()) }
    }
  }
}
