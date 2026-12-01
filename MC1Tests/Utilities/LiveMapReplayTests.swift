import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@MainActor
@Suite("Live Map replay")
struct LiveMapReplayTests {
  private final class Clock {
    var date = Date(timeIntervalSince1970: 1_000_000)
  }

  private let dataStart = Date(timeIntervalSince1970: 500_000)
  private let wallStart = Date(timeIntervalSince1970: 1_000_000)

  // MARK: - Clock

  @Test(arguments: [1.0, 2.0, 4.0, 8.0])
  func `the derived time advances at the rate`(rate: Double) {
    let clock = ReplayClock(dataTime: dataStart, wallTime: wallStart, rate: rate)
    #expect(clock.time(at: wallStart.addingTimeInterval(10)) == dataStart.addingTimeInterval(10 * rate))
  }

  @Test
  func `pause holds the time`() {
    var clock = ReplayClock(dataTime: dataStart, wallTime: wallStart, rate: 1)
    clock.setRate(0, at: wallStart.addingTimeInterval(5))
    #expect(clock.time(at: wallStart.addingTimeInterval(500)) == dataStart.addingTimeInterval(5))
  }

  // MARK: - View Model

  private func replayingViewModel(clock: Clock) -> LiveMapViewModel {
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.fetchIndexNodesForTesting = { _ in ([], []) }
    for offset in stride(from: 0.0, through: 100, by: 10) {
      viewModel.receive(LiveMapFixtures.floodEntry(
        path: [],
        payload: Data([UInt8(offset)]),
        receivedAt: dataStart.addingTimeInterval(offset)
      ))
    }
    viewModel.enterReplay()
    return viewModel
  }

  @Test(arguments: [true, false])
  func `deactivation freezes the time and reactivation restores the previous rate`(wasPlaying: Bool) {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.replaySpeed = .octuple
    if wasPlaying {
      viewModel.toggleReplayPlayback()
    }
    clock.date = clock.date.addingTimeInterval(1)
    let frozen = viewModel.replayTime(at: clock.date)

    viewModel.deactivate()
    clock.date = clock.date.addingTimeInterval(30)
    #expect(viewModel.replayTime(at: clock.date) == frozen)

    viewModel.activate()
    #expect(viewModel.isReplayPlaying == wasPlaying)
    #expect(viewModel.replayTime(at: clock.date) == frozen)
  }

  @Test
  func `scrubbing moves the time and replays arrivals from there, even ones that animated live`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.scrub(to: dataStart.addingTimeInterval(50))
    #expect(viewModel.replayTime(at: clock.date) == dataStart.addingTimeInterval(50))

    viewModel.toggleReplayPlayback()
    viewModel.tick(at: clock.date)
    #expect(replayStarts(viewModel).count == 1)

    clock.date = clock.date.addingTimeInterval(10)
    viewModel.tick(at: clock.date)
    // The arrival at +60 starts when replay reaches it; the one at +50 has finished.
    let starts = replayStarts(viewModel)
    #expect(starts.count == 1)
    #expect(starts.allSatisfy { abs($0.timeIntervalSince(clock.date)) < 1e-6 })
  }

  private func replayStarts(_ viewModel: LiveMapViewModel) -> [Date] {
    viewModel.scheduler.animations.filter { $0.id.replay > 0 }.map(\.start)
  }

  @Test
  func `replay stops at the end of the data`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.toggleReplayPlayback()
    clock.date = clock.date.addingTimeInterval(500)
    viewModel.tick(at: clock.date)

    #expect(!viewModel.isReplayPlaying)
    #expect(viewModel.replayTime(at: clock.date) == dataStart.addingTimeInterval(100))
  }

  @Test
  func `Live leaves replay and keeps collecting`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.receive(LiveMapFixtures.floodEntry(path: [], payload: Data([0xFF])))
    #expect(viewModel.arrivals.count == 12)

    viewModel.returnToLive()
    #expect(viewModel.mode == .live)
    #expect(viewModel.replayTime(at: clock.date) == nil)
  }

  // MARK: - Ruler

  private func entry(_ offset: TimeInterval, type: PayloadType = .groupText, id: UInt8) -> RxLogEntryDTO {
    LiveMapFixtures.floodEntry(payloadType: type, path: [], payload: Data([0xA0, id]), receivedAt: dataStart.addingTimeInterval(offset))
  }

  @Test
  func `entering Replay keeps the arrivals held while paused`() {
    let clock = Clock()
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.receive(entry(0, id: 1))
    viewModel.togglePause()
    let held = entry(10, id: 2)
    viewModel.receive(held)

    viewModel.enterReplay(returningTo: .paused)

    #expect(viewModel.arrivals.contains { $0.id == held.id })
    #expect(viewModel.pendingArrivals.isEmpty)
  }

  @Test
  func `a drag from Live opens Replay on the newest shown packet`() {
    let clock = Clock()
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.receive(entry(0, id: 1))
    let newest = entry(30, id: 2)
    viewModel.receive(newest)

    viewModel.beginScrubFromLive()

    #expect(viewModel.packetAtPlayhead(at: clock.date)?.packetHash == newest.packetHash)
  }

  @Test(arguments: [LiveMapMode.live, .paused])
  func `coming to rest on Now returns to where Replay began`(origin: LiveMapMode) {
    let clock = Clock()
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.receive(entry(0, id: 1))
    if origin == .paused {
      viewModel.togglePause()
    }
    let late = entry(10, id: 2)
    viewModel.receive(late)

    viewModel.beginScrubFromLive()
    viewModel.returnFromReplay()

    #expect(viewModel.mode == origin)
    #expect(viewModel.arrivals.contains { $0.id == late.id })
  }

  @Test
  func `touching the ruler holds playback and letting go resumes at the same speed`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.setReplaySpeed(.quadruple)
    viewModel.toggleReplayPlayback()

    viewModel.suspendPlaybackForScrub()
    let held = viewModel.replayTime(at: clock.date)
    clock.date = clock.date.addingTimeInterval(5)
    #expect(viewModel.replayTime(at: clock.date) == held)

    viewModel.scrub(to: dataStart.addingTimeInterval(20))
    viewModel.resumePlaybackAfterScrub()
    clock.date = clock.date.addingTimeInterval(1)
    #expect(viewModel.isReplayPlaying)
    #expect(viewModel.replayTime(at: clock.date) == dataStart.addingTimeInterval(24))
  }

  @Test
  func `a speed change while playing keeps the playhead continuous`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    viewModel.toggleReplayPlayback()
    clock.date = clock.date.addingTimeInterval(5)

    viewModel.setReplaySpeed(.octuple)
    #expect(viewModel.replayTime(at: clock.date) == dataStart.addingTimeInterval(5))
    clock.date = clock.date.addingTimeInterval(1)
    #expect(viewModel.replayTime(at: clock.date) == dataStart.addingTimeInterval(13))
  }

  @Test
  func `the packet at the playhead matches a linear scan`() {
    let clock = Clock()
    let viewModel = replayingViewModel(clock: clock)
    for offset in stride(from: 0.0, through: 105, by: 5) {
      let time = dataStart.addingTimeInterval(offset)
      viewModel.scrub(to: time)
      let expected = viewModel.packets
        .filter { $0.representative.receivedAt <= time }
        .max { $0.representative.receivedAt < $1.representative.receivedAt }
      #expect(viewModel.packetAtPlayhead(at: clock.date)?.packetHash == expected?.packetHash)
    }
  }

  @Test
  func `the timeline follows the filter and new arrivals`() {
    let clock = Clock()
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.receive(entry(0, id: 1))
    let advert = entry(10, type: .advert, id: 2)
    viewModel.receive(advert)
    #expect(viewModel.timeline.packetsByTime.count == 2)

    viewModel.setHidden(true, for: .advert)
    #expect(viewModel.timeline.packetsByTime.count == 1)

    viewModel.receive(entry(20, id: 3))
    #expect(viewModel.timeline.packetsByTime.count == 2)
    #expect(viewModel.timeline.newestTime == dataStart.addingTimeInterval(20))
  }
}
