import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("LiveMapSoundPolicy")
struct LiveMapSoundPolicyTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func crossing(_ kind: LiveMapAnimationScheduler.Crossing.Kind, packet: String, first: Bool = true) -> LiveMapAnimationScheduler.Crossing {
    LiveMapAnimationScheduler.Crossing(
      id: .init(
        animation: .init(packetHash: packet, route: .init(LiveMapRoute.empty)),
        waypoint: kind == .arrival ? 1 : 0
      ),
      kind: kind,
      time: now,
      coordinate: LiveMapFixtures.coordinate(40),
      payloadType: .groupText,
      isFirstOfPacket: first
    )
  }

  @Test
  func `only the first arrival of a packet sounds`() {
    var policy = LiveMapSoundPolicy()
    let selected = policy.select(
      [crossing(.arrival, packet: "a"), crossing(.arrival, packet: "a", first: false)],
      packetsInFlight: 1,
      at: now
    )
    #expect(selected.count == 1)
  }

  @Test
  func `hop ticks drop out when many packets are in flight`() {
    var policy = LiveMapSoundPolicy()
    let selected = policy.select(
      [crossing(.hop(index: 0, confidence: .exact), packet: "a"), crossing(.arrival, packet: "b")],
      packetsInFlight: LiveMapSoundPolicy.maxSoundingPackets + 1,
      at: now
    )
    #expect(selected.map(\.kind) == [.arrival])
  }

  @Test
  func `the rate cap keeps arrivals before hops`() {
    var policy = LiveMapSoundPolicy()
    let hops = (0..<LiveMapSoundPolicy.maxSoundsPerSecond).map { crossing(.hop(index: 0, confidence: .exact), packet: "h\($0)") }
    let selected = policy.select(hops + [crossing(.arrival, packet: "a")], packetsInFlight: 1, at: now)

    #expect(selected.count == LiveMapSoundPolicy.maxSoundsPerSecond)
    #expect(selected.first?.kind == .arrival)
    let overCap = policy.select([crossing(.arrival, packet: "b")], packetsInFlight: 1, at: now)
    #expect(overCap.isEmpty)
  }
}
