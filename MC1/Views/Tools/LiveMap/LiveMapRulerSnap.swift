import CoreGraphics

/// Where the timeline ruler comes to rest: the packet nearest the proposed playhead
/// position, or the Now edge when that is nearer.
enum LiveMapRulerSnap {
  /// `packetXs` is sorted ascending. Returns `x` unchanged when there is nothing to snap to.
  static func target(for x: CGFloat, packetXs: [CGFloat], nowX: CGFloat?) -> CGFloat {
    var best: CGFloat?
    func consider(_ candidate: CGFloat) {
      if best.map({ abs(candidate - x) < abs($0 - x) }) ?? true {
        best = candidate
      }
    }
    var low = 0
    var high = packetXs.count
    while low < high {
      let mid = (low + high) / 2
      if packetXs[mid] < x {
        low = mid + 1
      } else {
        high = mid
      }
    }
    if low < packetXs.count { consider(packetXs[low]) }
    if low > 0 { consider(packetXs[low - 1]) }
    if let nowX { consider(nowX) }
    return best ?? x
  }
}
