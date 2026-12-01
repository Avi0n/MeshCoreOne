import Foundation

/// Whether the Live Map shows arrivals as they come, holds them, or replays stored ones.
enum LiveMapMode: Equatable {
  case live
  case paused
  case replay(ReplayClock)

  var replayClock: ReplayClock? {
    if case let .replay(clock) = self { clock } else { nil }
  }

  var isReplay: Bool {
    replayClock != nil
  }
}
