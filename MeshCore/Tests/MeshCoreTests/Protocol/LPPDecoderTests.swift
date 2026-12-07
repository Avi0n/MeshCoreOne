// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
@testable import MeshCore
import Testing

@Suite("LPP Decoder")
struct LPPDecoderTests {
  @Test(arguments: [
    (Int16(-32768), [UInt8(0x01), 0x75, 0x80, 0x00], -32.768),
    (Int16(-12), [UInt8(0x01), 0x75, 0xFF, 0xF4], -0.012),
    (Int16(0), [UInt8(0x01), 0x75, 0x00, 0x00], 0.0),
    (Int16(32767), [UInt8(0x01), 0x75, 0x7F, 0xFF], 32.767),
  ])
  func `current encodes and decodes signed milliamps`(
    milliamps: Int16,
    expectedBytes: [UInt8],
    expectedAmps: Double
  ) throws {
    var encoder = LPPEncoder()
    encoder.addCurrent(channel: 1, milliamps: milliamps)
    let encoded = encoder.encode()
    #expect(encoded == Data(expectedBytes))

    let reading = try #require(LPPDecoder.decode(encoded).first)
    #expect(reading.channel == 1)
    #expect(reading.type == .current)
    #expect(reading.value == .float(expectedAmps))
  }

  @Test
  func `MMA parser decodes signed current entries`() throws {
    let payload = Data([
      0x01, 0x75,
      0xFF, 0xF4,
      0x00, 0x64,
      0xFF, 0xFB,
    ])

    let entry = try #require(MMAParser.parse(payload).first)
    #expect(entry.channel == 1)
    #expect(entry.type == "Current")
    #expect(entry.min == -0.012)
    #expect(entry.max == 0.100)
    #expect(entry.avg == -0.005)
  }
}
