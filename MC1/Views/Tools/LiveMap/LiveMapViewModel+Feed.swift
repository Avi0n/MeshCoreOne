import Foundation
import MC1Services

extension LiveMapViewModel {
  // MARK: - Feed

  /// Shown traffic on the timeline ruler, built once per change to the arrivals or the filter.
  var timeline: LiveMapTimelineModel {
    // Read both inputs so observers of the timeline are told when either changes.
    _ = arrivals
    _ = hiddenPayloadTypes
    if let timelineCache { return timelineCache }
    let built = LiveMapTimelineModel(arrivals: arrivals, hiddenPayloadTypes: hiddenPayloadTypes)
    timelineCache = built
    return built
  }

  /// Visible packets, newest first.
  var packets: [LiveMapPacket] {
    timeline.packets
  }

  var latestPacket: LiveMapPacket? {
    packets.first
  }

  func packetCount(within window: TimeInterval, at date: Date) -> Int {
    let cutoff = date.addingTimeInterval(-window)
    return Set(arrivals.lazy.prefix { $0.receivedAt >= cutoff }.map(\.packetHash)).count
  }

  func isHidden(_ type: PayloadType) -> Bool {
    hiddenPayloadTypes.contains(type)
  }

  func setHidden(_ hidden: Bool, for type: PayloadType) {
    if hidden {
      hiddenPayloadTypes.insert(type)
    } else {
      hiddenPayloadTypes.remove(type)
    }
  }

  /// Distinct routes of the selected packet, first heard first.
  var selectedRoutes: [LiveMapRoute] {
    var seen = Set<LiveMapAnimationScheduler.RouteSignature>()
    return selectedArrivals.map(route(for:)).filter { seen.insert(.init($0)).inserted }
  }

  /// Distinct packets with a streak or pulse still showing.
  func packetsInFlight(at date: Date) -> Int {
    Set(scheduler.activeAnimations(at: date).map(\.id.packetHash)).count
  }
}
