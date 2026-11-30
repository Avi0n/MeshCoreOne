import Foundation

/// Which crossings make a sound. Repetition is handled by playing fewer sounds, never by varying them:
/// one arrival per packet, hop ticks drop out first when busy, and a per-second cap.
struct LiveMapSoundPolicy {
  /// Above this many packets in flight, hop ticks are skipped. Provisional; tuned on a real mesh.
  static let maxSoundingPackets = 4
  /// Provisional; tuned on a real mesh.
  static let maxSoundsPerSecond = 8
  static let rateWindow: TimeInterval = 1

  private var playedAt: [Date] = []

  /// The crossings to sound, arrivals first, recording them against the rate cap.
  mutating func select(
    _ crossings: [LiveMapAnimationScheduler.Crossing],
    packetsInFlight: Int,
    at now: Date
  ) -> [LiveMapAnimationScheduler.Crossing] {
    playedAt.removeAll { now.timeIntervalSince($0) >= Self.rateWindow }
    let arrivals = crossings.filter { $0.kind == .arrival && $0.isFirstOfPacket }
    let hops = packetsInFlight > Self.maxSoundingPackets ? [] : crossings.filter { $0.kind != .arrival }
    var selected: [LiveMapAnimationScheduler.Crossing] = []
    for crossing in arrivals + hops where playedAt.count < Self.maxSoundsPerSecond {
      playedAt.append(now)
      selected.append(crossing)
    }
    return selected
  }
}
