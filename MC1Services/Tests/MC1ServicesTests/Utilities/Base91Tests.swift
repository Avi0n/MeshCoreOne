import Foundation
@testable import MC1Services
import Testing

struct Base91Tests {
  @Test
  func `round-trips binary payloads identically between Base91 and MCOImageBase91`() throws {
    let samples: [Data] = [
      Data(),
      Data([0x00]),
      Data([0xFF]),
      Data([0x44, 0x50, 0x07, 0x3C, 0x51, 0x0C]),
      Data(0..<64),
      Data((0..<128).map { UInt8(($0 * 37 + 11) & 0xFF) })
    ]
    for sample in samples {
      let encoded = Base91.encode(sample)
      #expect(MCOImageBase91.encode(sample) == encoded)
      let decoded = try Base91.decode(encoded)
      #expect(decoded == sample)
      #expect(try MCOImageBase91.decode(encoded) == sample)
    }
  }

  @Test
  func `invalid characters throw Base91Error and map to MCOImageCodecError`() {
    #expect(throws: Base91Error.invalidCharacter) {
      try Base91.decode("invalid space")
    }
    #expect(throws: MCOImageCodecError.damaged) {
      try MCOImageBase91.decode("invalid space")
    }
  }
}
