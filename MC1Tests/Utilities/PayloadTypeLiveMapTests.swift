@testable import MC1
import MC1Services
import Testing

@Suite("PayloadType Live Map")
struct PayloadTypeLiveMapTests {
  @Test
  func `liveMapFilterOrder lists every payload type once`() {
    let order = PayloadType.liveMapFilterOrder
    #expect(order.count == PayloadType.allCases.count)
    #expect(Set(order) == Set(PayloadType.allCases))
  }
}
