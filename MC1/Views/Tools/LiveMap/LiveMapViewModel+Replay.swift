import Foundation
import MC1Services

extension LiveMapViewModel {
  /// The stored arrivals replay can show, oldest first.
  var replayRange: ClosedRange<Date>? {
    guard let newest = arrivals.first?.receivedAt, let oldest = arrivals.last?.receivedAt else { return nil }
    return oldest...newest
  }

  func replayTime(at date: Date) -> Date? {
    mode.replayClock?.time(at: date)
  }

  var isReplayPlaying: Bool {
    mode.replayClock?.isPlaying ?? false
  }

  /// Opens Replay paused at `time`, or at the start of the stored window. Arrivals held
  /// while paused join the history first, so none are lost.
  func enterReplay(at time: Date? = nil, returningTo origin: LiveMapMode = .live) {
    flushPending()
    guard let range = replayRange else { return }
    let start = clamped(time ?? range.lowerBound, to: range)
    modeBeforeReplay = origin == .paused ? .paused : .live
    mode = .replay(ReplayClock(dataTime: start, wallTime: now()))
    replayFedThrough = nil
    rateBeforeScrub = nil
    animationPass += 1
  }

  /// Leaves Live or paused for Replay at the newest shown packet, where the ruler already rests.
  func beginScrubFromLive() {
    guard !mode.isReplay else { return }
    enterReplay(at: timeline.packetTimes.last ?? timeline.newestTime, returningTo: mode)
  }

  func toggleReplayPlayback() {
    guard var clock = mode.replayClock else { return }
    let date = now()
    if clock.isPlaying {
      clock.setRate(0, at: date)
    } else {
      if let range = replayRange, clock.time(at: date) >= range.upperBound {
        clock.seek(to: range.lowerBound, at: date)
        replayFedThrough = nil
        animationPass += 1
      }
      clock.setRate(replaySpeed.rawValue, at: date)
    }
    mode = .replay(clock)
  }

  func setReplaySpeed(_ speed: LiveMapReplaySpeed) {
    replaySpeed = speed
    guard var clock = mode.replayClock, clock.isPlaying else { return }
    clock.setRate(speed.rawValue, at: now())
    mode = .replay(clock)
  }

  /// Holds playback while the user drives the ruler, so the two never fight over it.
  func suspendPlaybackForScrub() {
    guard var clock = mode.replayClock, clock.isPlaying else { return }
    rateBeforeScrub = clock.rate
    clock.setRate(0, at: now())
    mode = .replay(clock)
  }

  /// Resumes a playback the user interrupted, from where the ruler came to rest.
  func resumePlaybackAfterScrub() {
    guard let rate = rateBeforeScrub, var clock = mode.replayClock else { return }
    rateBeforeScrub = nil
    clock.setRate(rate, at: now())
    replayFedThrough = nil
    mode = .replay(clock)
  }

  func scrub(to time: Date) {
    guard var clock = mode.replayClock, let range = replayRange else { return }
    let target = clamped(time, to: range)
    clock.seek(to: target, at: now())
    replayFedThrough = nil
    animationPass += 1
    mode = .replay(clock)
  }

  func returnToLive() {
    mode = .live
    replayFedThrough = nil
    rateBeforeDeactivation = nil
    rateBeforeScrub = nil
    lastTrailRefresh = nil
    updateTrailDisplayDate(now())
  }

  /// A rest on the ruler's Now edge: back to Live, or to paused if Replay began paused.
  func returnFromReplay() {
    let origin = modeBeforeReplay
    returnToLive()
    mode = origin
  }

  /// The newest packet first heard at or before the playhead.
  func packetAtPlayhead(at date: Date) -> LiveMapPacket? {
    guard let time = replayTime(at: date) else { return nil }
    return timeline.packetIndex(atOrBefore: time).map { timeline.packetsByTime[$0] }
  }

  /// VoiceOver steps one packet. Stepping back from Live enters Replay at the newest packet;
  /// stepping past the newest returns to where Replay began.
  func stepReplay(forward: Bool) {
    let times = timeline.packetTimes
    guard let time = replayTime(at: now()) else {
      if !forward { beginScrubFromLive() }
      return
    }
    if forward {
      if let next = times.first(where: { $0 > time }) {
        scrub(to: next)
      } else {
        returnFromReplay()
      }
    } else if let previous = times.last(where: { $0 < time }) {
      scrub(to: previous)
    }
  }

  /// Schedules each stored arrival at the wall time replay reaches it, and stops at the end of the data.
  func feedReplay(at date: Date) {
    guard var clock = mode.replayClock, clock.isPlaying, let range = replayRange else { return }
    let through = min(clock.time(at: date), range.upperBound)
    // Nil after a seek: the arrival exactly at the seek time still plays.
    let fedThrough = replayFedThrough
    let from = fedThrough ?? clock.anchorDataTime
    if through >= from {
      for entry in arrivals.reversed() where entry.receivedAt <= through
        && (fedThrough.map { entry.receivedAt > $0 } ?? (entry.receivedAt >= from)) {
        let start = clock.wallTime(reaching: entry.receivedAt) ?? date
        animate(entry, at: start, speed: clock.rate, pass: animationPass)
      }
      replayFedThrough = through
    }
    if clock.time(at: date) >= range.upperBound {
      clock.setRate(0, at: date)
      clock.seek(to: range.upperBound, at: date)
      mode = .replay(clock)
    }
  }

  private func clamped(_ time: Date, to range: ClosedRange<Date>) -> Date {
    min(max(time, range.lowerBound), range.upperBound)
  }
}
