import CoreGraphics
import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@MainActor
@Suite("LiveMapTimelineModel")
struct LiveMapTimelineModelTests {
  private typealias Model = LiveMapTimelineModel

  private let start = Date(timeIntervalSince1970: 500_000)
  private let tolerance: CGFloat = 1e-6

  /// Builds a model from offsets in seconds after `start`, each a distinct packet.
  private func model(offsets: [TimeInterval], hidden: Set<PayloadType> = []) -> Model {
    let arrivals = offsets.enumerated().map { index, offset in
      LiveMapFixtures.floodEntry(
        path: [],
        payload: withUnsafeBytes(of: UInt32(index)) { Data($0) },
        receivedAt: start.addingTimeInterval(offset)
      )
    }
    return Model(arrivals: arrivals.reversed(), hiddenPayloadTypes: hidden)
  }

  private func date(_ offset: TimeInterval) -> Date {
    start.addingTimeInterval(offset)
  }

  @Test
  func `a position maps back to its date`() throws {
    let model = model(offsets: [0, 30, 90, 600, 620])
    for offset in [0.0, 45, 90, 610, 620] {
      let roundTrip = try #require(model.date(atX: model.x(of: date(offset))))
      #expect(abs(roundTrip.timeIntervalSince(date(offset))) < 1e-6)
    }
  }

  @Test(arguments: [3, 300])
  func `a minute has the same width however long the history`(minutes: Int) {
    let offsets = (0...minutes).map { TimeInterval($0 * 60) }
    let model = model(offsets: offsets)
    let width = model.x(of: date(120)) - model.x(of: date(60))
    #expect(abs(width - Model.pointsPerMinute) < tolerance)
  }

  @Test
  func `an idle stretch longer than the compression limit becomes one fixed break`() throws {
    let threeDays: TimeInterval = 3 * 24 * 60 * 60
    let model = model(offsets: [0, 60, threeDays, threeDays + 60])

    #expect(model.gaps.count == 1)
    #expect(model.gaps.first?.duration == threeDays - 60)
    let first = try #require(model.spans.first)
    let second = try #require(model.spans.last)
    #expect(abs(second.x - (first.x + first.width) - Model.gapWidth) < tolerance)
    #expect(model.buckets.reduce(0) { $0 + $1.count } == 4)
  }

  @Test
  func `a visible stretch finds only the breaks it overlaps`() throws {
    let model = model(offsets: [0, 1000, 2000, 3000])
    let second = try #require(model.gaps.dropFirst().first)

    let nearSecond = model.gapsOverlapping((second.x - 1)..<(second.x + 1))

    #expect(nearSecond.map(\.x) == [second.x])
    #expect(model.gapsOverlapping(0..<model.totalWidth).count == model.gaps.count)
  }

  @Test
  func `a position finds the bar drawn there and nothing between bars`() throws {
    let model = model(offsets: [0, 1000])
    let bar = try #require(model.buckets.last)

    let inside = model.bucketIndex(atX: bar.x + bar.width / 2)
    let inGap = model.bucketIndex(atX: bar.x - Model.gapWidth / 2)

    #expect(inside == model.buckets.count - 1)
    #expect(inGap == nil)
  }

  @Test
  func `bars stay inside their span and end at its newest arrival`() throws {
    let model = model(offsets: [0, 90, 1000, 1030, 1150])
    for bucket in model.buckets {
      #expect(model.spans.contains { $0.x - tolerance <= bucket.x && bucket.x + bucket.width <= $0.x + $0.width + tolerance })
    }
    let newest = try #require(model.buckets.last)
    #expect(abs(newest.x + newest.width - model.totalWidth) < tolerance)
    #expect(model.buckets.reduce(0) { $0 + $1.count } == 5)
  }

  @Test
  func `a full history of sparse arrivals stays within the width bound`() {
    let spacing: TimeInterval = 20 * 60
    let model = model(offsets: (0..<LiveMapViewModel.maxArrivals).map { TimeInterval($0) * spacing })
    let perArrival = Model.width(of: Model.rulerGapCompression) + Model.gapWidth
    #expect(model.totalWidth <= CGFloat(LiveMapViewModel.maxArrivals) * perArrival)
  }

  @Test
  func `trimming the oldest arrival shifts a fixed date by the trimmed width`() throws {
    let inSpan = model(offsets: [0, 60, 120, 180])
    let inSpanTrimmed = model(offsets: [60, 120, 180])
    #expect(abs(inSpan.x(of: date(180)) - inSpanTrimmed.x(of: date(180)) - Model.width(of: 60)) < tolerance)

    let isolated = model(offsets: [0, 1000, 1060, 1120])
    let isolatedTrimmed = model(offsets: [1000, 1060, 1120])
    let trimmedSpan = try #require(isolated.spans.first)
    let shift = isolated.x(of: date(1060)) - isolatedTrimmed.x(of: date(1060))
    #expect(abs(shift - trimmedSpan.width - Model.gapWidth) < tolerance)
  }

  @Test
  func `hidden types are left off the ruler`() {
    let shown = LiveMapFixtures.floodEntry(path: [], payload: Data([1]), receivedAt: date(0))
    let hidden = LiveMapFixtures.floodEntry(payloadType: .advert, path: [], payload: Data([2]), receivedAt: date(60))
    let model = Model(arrivals: [hidden, shown], hiddenPayloadTypes: [.advert])

    #expect(model.packetsByTime.map(\.packetHash) == [shown.packetHash])
    #expect(model.newestTime == date(0))
  }

  @Test(arguments: [(CGFloat(0), CGFloat(10)), (29, 10), (31, 50), (70, 90), (95, 90)])
  func `ruler snap targets the nearest packet`(proposed: CGFloat, expected: CGFloat) {
    #expect(Model.snapTarget(for: proposed, packetXs: [10, 50, 90], nowX: nil) == expected)
  }

  @Test
  func `ruler snap targets Now when that is nearer`() {
    #expect(Model.snapTarget(for: 110, packetXs: [10, 50, 90], nowX: 120) == 120)
    #expect(Model.snapTarget(for: 100, packetXs: [10, 50, 90], nowX: 120) == 90)
  }

  @Test
  func `ruler snap keeps position with nothing to snap to`() {
    #expect(Model.snapTarget(for: 42, packetXs: [], nowX: nil) == 42)
  }
}
