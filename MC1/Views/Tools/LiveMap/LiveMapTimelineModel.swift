import CoreGraphics
import Foundation
import MC1Services

/// The shown traffic laid out on the ruler in points: close packets share a span at `pointsPerMinute`,
/// and a longer idle stretch becomes a fixed-width break, so the width is bounded by the arrival cap.
struct LiveMapTimelineModel: Equatable {
  /// Provisional; tuned on a real mesh.
  static let rulerGapCompression: TimeInterval = 5 * 60
  static let bucketDuration: TimeInterval = 60
  /// About fifteen minutes across a phone-width sheet.
  static let pointsPerMinute: CGFloat = 24
  static let gapWidth: CGFloat = 32

  /// Traffic with no idle stretch longer than `rulerGapCompression`. A span shorter than
  /// one bucket is padded on its leading side, so its newest arrival sits at its trailing edge.
  struct Span: Equatable {
    let start: Date
    let end: Date
    let x: CGFloat
    let width: CGFloat

    /// The time drawn at the span's leading edge.
    var drawnStart: Date {
      end.addingTimeInterval(-max(end.timeIntervalSince(start), LiveMapTimelineModel.bucketDuration))
    }
  }

  /// A minute with traffic, counted back from its span's trailing edge so a bar never
  /// crosses into a gap. A span's oldest bucket can be narrower. Empty minutes are not stored.
  struct Bucket: Equatable {
    let x: CGFloat
    let width: CGFloat
    let count: Int
  }

  struct Gap: Equatable {
    let start: Date
    let end: Date
    let x: CGFloat

    var duration: TimeInterval {
      end.timeIntervalSince(start)
    }
  }

  static let empty = LiveMapTimelineModel(arrivals: [], hiddenPayloadTypes: [])

  /// Shown packets, newest first, as the feed lists them.
  let packets: [LiveMapPacket]
  /// Shown packets ordered by when each was first heard, oldest first.
  let packetsByTime: [LiveMapPacket]
  /// The first-heard time of each packet in `packetsByTime`.
  let packetTimes: [Date]
  /// The ruler position of each packet in `packetsByTime`.
  let packetXs: [CGFloat]
  let spans: [Span]
  /// Sorted by `x`.
  let buckets: [Bucket]
  let gaps: [Gap]
  /// The busiest minute across the whole history, so bars rescale only on a new peak.
  let maximumCount: Int
  let totalWidth: CGFloat

  private let spanStarts: [Date]
  private let spanXs: [CGFloat]
  private let bucketXs: [CGFloat]
  private let gapXs: [CGFloat]

  /// `arrivals` are newest first, as the view model stores them.
  init(arrivals: [RxLogEntryDTO], hiddenPayloadTypes: Set<PayloadType>) {
    let shown = arrivals.filter { !hiddenPayloadTypes.contains($0.payloadType) }
    packets = LiveMapPacket.group(shown)
    packetsByTime = packets.sorted { $0.representative.receivedAt < $1.representative.receivedAt }

    let times = shown.map(\.receivedAt).sorted()
    var spans: [Span] = []
    var gaps: [Gap] = []
    var x: CGFloat = 0
    var start: Date?
    var end: Date?
    func closeSpan() {
      guard let start, let end else { return }
      let width = Self.width(of: max(end.timeIntervalSince(start), Self.bucketDuration))
      spans.append(Span(start: start, end: end, x: x, width: width))
      x += width
    }
    for time in times {
      if let last = end, time.timeIntervalSince(last) > Self.rulerGapCompression {
        closeSpan()
        gaps.append(Gap(start: last, end: time, x: x))
        x += Self.gapWidth
        start = time
      } else if start == nil {
        start = time
      }
      end = time
    }
    closeSpan()
    self.spans = spans
    self.gaps = gaps
    gapXs = gaps.map(\.x)
    totalWidth = x
    let starts = spans.map(\.start)
    spanStarts = starts
    spanXs = spans.map(\.x)

    let buckets = Self.buckets(times: times, spans: spans, starts: starts)
    self.buckets = buckets
    bucketXs = buckets.map(\.x)
    maximumCount = buckets.map(\.count).max() ?? 0

    let firstHeard = packetsByTime.map(\.representative.receivedAt)
    packetTimes = firstHeard
    packetXs = firstHeard.map { Self.x(of: $0, spans: spans, starts: starts) }
  }

  var isEmpty: Bool {
    spans.isEmpty
  }

  /// The newest shown arrival, at the trailing edge.
  var newestTime: Date? {
    spans.last?.end
  }

  /// Ruler position of a date; dates in a gap spread across its width.
  func x(of date: Date) -> CGFloat {
    Self.x(of: date, spans: spans, starts: spanStarts)
  }

  /// The date at a ruler position, the inverse of `x(of:)` within the drawn range.
  func date(atX x: CGFloat) -> Date? {
    guard let first = spans.first, let last = spans.last else { return nil }
    let index = Self.insertionIndex(of: x, in: spanXs) { $0 <= $1 } - 1
    guard index >= 0 else { return first.start }
    let span = spans[index]
    if x <= span.x + span.width {
      let fraction = span.width > 0 ? Double((x - span.x) / span.width) : 1
      let drawnStart = span.drawnStart
      return max(span.start, drawnStart.addingTimeInterval(fraction * span.end.timeIntervalSince(drawnStart)))
    }
    guard index < gaps.count else { return last.end }
    let gap = gaps[index]
    let fraction = Double((x - span.x - span.width) / Self.gapWidth)
    return gap.start.addingTimeInterval(min(max(fraction, 0), 1) * gap.duration)
  }

  /// Index in `packetsByTime` of the newest packet first heard at or before `date`.
  func packetIndex(atOrBefore date: Date) -> Int? {
    let index = Self.insertionIndex(of: date, in: packetTimes) { $0 <= $1 }
    return index > 0 ? index - 1 : nil
  }

  /// Index in `buckets` of the bar drawn at `x`, or nil between bars.
  func bucketIndex(atX x: CGFloat) -> Int? {
    let index = Self.insertionIndex(of: x, in: bucketXs) { $0 <= $1 } - 1
    guard index >= 0, x < buckets[index].x + buckets[index].width else { return nil }
    return index
  }

  /// Buckets that overlap `range`.
  func bucketsOverlapping(_ range: Range<CGFloat>) -> ArraySlice<Bucket> {
    let bucketWidth = Self.width(of: Self.bucketDuration)
    let lower = Self.insertionIndex(of: range.lowerBound - bucketWidth, in: bucketXs) { $0 <= $1 }
    let upper = Self.insertionIndex(of: range.upperBound, in: bucketXs) { $0 < $1 }
    return buckets[lower..<max(lower, upper)]
  }

  /// `times` are sorted ascending and all fall inside `spans`. Buckets come out sorted by `x`.
  /// Breaks that overlap `range`.
  func gapsOverlapping(_ range: Range<CGFloat>) -> ArraySlice<Gap> {
    let lower = Self.insertionIndex(of: range.lowerBound - Self.gapWidth, in: gapXs) { $0 <= $1 }
    let upper = Self.insertionIndex(of: range.upperBound, in: gapXs) { $0 < $1 }
    return gaps[lower..<max(lower, upper)]
  }

  private static func buckets(times: [Date], spans: [Span], starts: [Date]) -> [Bucket] {
    let bucketWidth = width(of: bucketDuration)
    var buckets: [Bucket] = []
    var spanIndex = 0
    var counts: [Int: Int] = [:]
    func closeSpan() {
      let span = spans[spanIndex]
      let trailing = span.x + span.width
      for offset in counts.keys.sorted(by: >) {
        let left = max(span.x, trailing - CGFloat(offset + 1) * bucketWidth)
        let right = trailing - CGFloat(offset) * bucketWidth
        buckets.append(Bucket(x: left, width: right - left, count: counts[offset] ?? 0))
      }
      counts.removeAll()
    }
    for time in times {
      while time > spans[spanIndex].end {
        closeSpan()
        spanIndex += 1
      }
      let span = spans[spanIndex]
      let lastOffset = max(0, Int((span.width / bucketWidth).rounded(.up)) - 1)
      let fromTrailing = span.x + span.width - x(of: time, spans: spans, starts: starts)
      counts[min(lastOffset, Int(fromTrailing / bucketWidth)), default: 0] += 1
    }
    if !spans.isEmpty {
      closeSpan()
    }
    return buckets
  }

  static func width(of duration: TimeInterval) -> CGFloat {
    CGFloat(duration / 60) * pointsPerMinute
  }

  private static func x(of date: Date, spans: [Span], starts: [Date]) -> CGFloat {
    guard let first = spans.first else { return 0 }
    let index = insertionIndex(of: date, in: starts) { $0 <= $1 } - 1
    guard index >= 0 else { return first.x }
    let span = spans[index]
    if date <= span.end {
      let drawnStart = span.drawnStart
      let fraction = date.timeIntervalSince(drawnStart) / span.end.timeIntervalSince(drawnStart)
      return span.x + span.width * CGFloat(fraction)
    }
    let gapStart = span.x + span.width
    guard index + 1 < spans.count else { return gapStart }
    let next = spans[index + 1]
    let fraction = date.timeIntervalSince(span.end) / next.start.timeIntervalSince(span.end)
    return gapStart + (next.x - gapStart) * CGFloat(fraction)
  }

  /// Where the ruler comes to rest: the packet nearest the proposed playhead position,
  /// or the Now edge when that is nearer. `packetXs` is sorted ascending.
  static func snapTarget(for x: CGFloat, packetXs: [CGFloat], nowX: CGFloat?) -> CGFloat {
    var best: CGFloat?
    func consider(_ candidate: CGFloat) {
      if best.map({ abs(candidate - x) < abs($0 - x) }) ?? true {
        best = candidate
      }
    }
    let index = insertionIndex(of: x, in: packetXs) { $0 < $1 }
    if index < packetXs.count { consider(packetXs[index]) }
    if index > 0 { consider(packetXs[index - 1]) }
    if let nowX { consider(nowX) }
    return best ?? x
  }

  /// The first index whose element does not satisfy `isBefore(element, value)`.
  private static func insertionIndex<T>(of value: T, in sorted: [T], isBefore: (T, T) -> Bool) -> Int {
    var low = 0
    var high = sorted.count
    while low < high {
      let mid = (low + high) / 2
      if isBefore(sorted[mid], value) {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low
  }
}
