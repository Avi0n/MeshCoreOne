import Foundation

/// Replay time as an anchor plus a rate, like `CMTimebase`. Paused is rate 0. Every
/// change re-anchors at the current replay time first, so no change makes the time jump.
struct ReplayClock: Equatable {
  private(set) var anchorDataTime: Date
  private(set) var anchorWallTime: Date
  private(set) var rate: Double

  init(dataTime: Date, wallTime: Date, rate: Double = 0) {
    anchorDataTime = dataTime
    anchorWallTime = wallTime
    self.rate = rate
  }

  var isPlaying: Bool {
    rate > 0
  }

  func time(at now: Date) -> Date {
    anchorDataTime.addingTimeInterval(now.timeIntervalSince(anchorWallTime) * rate)
  }

  /// The wall time at which replay reaches `dataTime`, or nil while paused.
  func wallTime(reaching dataTime: Date) -> Date? {
    guard rate > 0 else { return nil }
    return anchorWallTime.addingTimeInterval(dataTime.timeIntervalSince(anchorDataTime) / rate)
  }

  mutating func setRate(_ newRate: Double, at now: Date) {
    reanchor(at: now)
    rate = newRate
  }

  mutating func seek(to dataTime: Date, at now: Date) {
    anchorDataTime = dataTime
    anchorWallTime = now
  }

  private mutating func reanchor(at now: Date) {
    anchorDataTime = time(at: now)
    anchorWallTime = now
  }
}
