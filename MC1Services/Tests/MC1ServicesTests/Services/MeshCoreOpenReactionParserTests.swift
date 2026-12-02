import Foundation
@testable import MC1Services
import Testing

@Suite("MeshCoreOpenReactionParser Tests")
struct MeshCoreOpenReactionParserTests {
  // MARK: - Parse Format Tests

  @Test(arguments: [
    ("r:a1b2:00", "👍", "a1b2"),
    ("r:ff00:05", "🔥", "ff00"),
    ("r:abcd:b7", "🚀", "abcd"),
  ])
  func `Parses valid reaction formats`(input: String, expectedEmoji: String, expectedHash: String) {
    let result = MeshCoreOpenReactionParser.parse(input)

    #expect(result?.emoji == expectedEmoji)
    #expect(result?.dartHash == expectedHash)
  }

  @Test(arguments: [
    "",
    "hello world",
    "x:a1b2:00",
    "r:A1B2:00",
    "r:a1b2:0A",
    "r:a1b:00",
    "r:a1b2c:00",
    "r-a1b2-00",
    "r:a1b2:b8",
    "@[AlphaNode]👍\n7f3a9c12",
    "👍\n7f3a9c12",
  ])
  func `Rejects invalid reaction formats`(input: String) {
    #expect(MeshCoreOpenReactionParser.parse(input) == nil)
  }

  // MARK: - Emoji Index Mapping Tests

  @Test
  func `Spot-check emoji indices across all categories`() {
    #expect(MeshCoreOpenReactionParser.parse("r:0000:00")?.emoji == "👍")
    #expect(MeshCoreOpenReactionParser.parse("r:0000:02")?.emoji == "😂")
    #expect(MeshCoreOpenReactionParser.parse("r:0000:03")?.emoji == "🎉")

    #expect(MeshCoreOpenReactionParser.parse("r:0000:06")?.emoji == "😀")
    #expect(MeshCoreOpenReactionParser.parse("r:0000:45")?.emoji == "😶")

    #expect(MeshCoreOpenReactionParser.parse("r:0000:46")?.emoji == "👍")
    #expect(MeshCoreOpenReactionParser.parse("r:0000:66")?.emoji == "💪")

    #expect(MeshCoreOpenReactionParser.parse("r:0000:67")?.emoji == "❤️")

    #expect(MeshCoreOpenReactionParser.parse("r:0000:87")?.emoji == "🎉")
  }

  // MARK: - Dart String Hash Tests

  @Test
  func `Dart hash of empty input produces 1`() {
    // Dart maps an empty hash of 0 to 1.
    #expect(MeshCoreOpenReactionParser.dartStringHash([]) == 1)
  }

  @Test
  func `Dart hash matches known Dart VM output for 'hello'`() {
    // In Dart: "hello".hashCode == 150804507.
    let hash = MeshCoreOpenReactionParser.dartStringHash(Array("hello".utf16))
    #expect(hash == 150_804_507)
  }

  // MARK: - Hash Computation Tests

  @Test
  func `computeReactionHash returns 4-char lowercase hex`() {
    let hash = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: "AlphaNode",
      text: "Hello world"
    )
    #expect(hash.count == 4)
    #expect(hash.allSatisfy { $0.isHexDigit && !$0.isUppercase })
  }

  @Test
  func `computeReactionHash with nil sender (DM mode)`() {
    let dmHash = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: nil,
      text: "Hello world"
    )
    #expect(dmHash.count == 4)

    let channelHash = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: "Node",
      text: "Hello world"
    )
    #expect(dmHash != channelHash)
  }

  @Test
  func `computeReactionHash truncates text to 5 UTF-16 code units`() {
    let hash1 = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: "Node",
      text: "Hello"
    )
    let hash2 = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: "Node",
      text: "Hello world"
    )
    #expect(hash1 == hash2)
  }

  @Test
  func `computeReactionHash handles emoji in text (multi-code-unit)`() {
    // 🎉 is 2 UTF-16 code units (surrogate pair), so "🎉abc" is 5 code units.
    let hash1 = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: nil,
      text: "🎉abc"
    )
    #expect(hash1.count == 4)

    let hash2 = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: nil,
      text: "🎉abcdef"
    )
    #expect(hash1 == hash2)
  }

  @Test
  func `computeReactionHash is internally consistent`() {
    let testUnits = Array("1700000000AHello".utf16)
    let fullHash = MeshCoreOpenReactionParser.dartStringHash(testUnits)
    let expected = String(format: "%04x", fullHash & 0xFFFF)

    let computed = MeshCoreOpenReactionParser.computeReactionHash(
      timestamp: 1_700_000_000,
      senderName: "A",
      text: "Hello"
    )
    #expect(computed == expected)
  }
}
