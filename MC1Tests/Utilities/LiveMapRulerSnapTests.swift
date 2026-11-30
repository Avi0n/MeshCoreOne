import CoreGraphics
@testable import MC1
import Testing

@Suite("LiveMapRulerSnap")
struct LiveMapRulerSnapTests {
  private let packetXs: [CGFloat] = [10, 50, 90]

  @Test(arguments: [(CGFloat(0), CGFloat(10)), (29, 10), (31, 50), (70, 90), (95, 90)])
  func `it snaps to the nearest packet`(proposed: CGFloat, expected: CGFloat) {
    #expect(LiveMapRulerSnap.target(for: proposed, packetXs: packetXs, nowX: nil) == expected)
  }

  @Test
  func `it snaps to Now when that is nearer`() {
    #expect(LiveMapRulerSnap.target(for: 110, packetXs: packetXs, nowX: 120) == 120)
    #expect(LiveMapRulerSnap.target(for: 100, packetXs: packetXs, nowX: 120) == 90)
  }

  @Test
  func `with nothing to snap to it keeps the position`() {
    #expect(LiveMapRulerSnap.target(for: 42, packetXs: [], nowX: nil) == 42)
  }
}
