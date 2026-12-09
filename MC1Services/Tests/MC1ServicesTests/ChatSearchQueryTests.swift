import Foundation
@testable import MC1Services
import Testing

@Suite("ChatSearchQuery")
struct ChatSearchQueryTests {
  @Test
  func `multi-token query requires all tokens regardless of order and diacritics`() {
    let query = ChatSearchQuery(rawQuery: "  Café   NORTH  ")
    #expect(query.tokens == ["Café", "NORTH"])

    #expect(query.matches(rawText: "North side of the cafe is clear"))
    #expect(!query.matches(rawText: "North side only"))
    #expect(!query.matches(rawText: "Cafe only"))
  }

  @Test
  func `mention and contact share tokens match normalized display text`() {
    let mentionQuery = ChatSearchQuery(rawQuery: "@Alice")
    #expect(mentionQuery.matches(rawText: "Hey @[Alice] meet at base"))

    let pubkey = Data(repeating: 0xAB, count: 32).uppercaseHexString()
    let shareText = "Contact <\(pubkey):1:Ranger Bob> arrived"
    let shareQuery = ChatSearchQuery(rawQuery: "Ranger Bob")
    #expect(shareQuery.matches(rawText: shareText))
  }

  @Test
  func `MECP emergency codes match decoded phrases and guard oversized payloads`() {
    let mecp = "MECP/0/M01"
    let display = MECPCatalog.displayText(mecp)
    let firstWord = display.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "Medical"
    let query = ChatSearchQuery(rawQuery: firstWord)

    #expect(query.matches(rawText: mecp))

    let oversized = mecp + " " + String(repeating: "x", count: 600)
    #expect(!query.matches(rawText: oversized))
  }

  @Test
  func `MCOimg payloads are excluded from text search`() throws {
    let payload = Data([0x13, 0x01, 0x02, 0x03, 0x04])
    let imageText = try MCOImageCodec.text(fromAppPayload: payload)
    let bodyToken = String(imageText.dropFirst(4).prefix(2))
    let query = ChatSearchQuery(rawQuery: bodyToken)

    #expect(!query.matches(rawText: imageText))
  }

  @Test
  func `highlightRanges merges overlapping and adjacent ranges safely`() {
    let text = AttributedString("AlphaBeta alpha")
    let ranges = ChatSearchQuery.highlightRanges(for: ["alpha", "phab", "beta"], in: text)

    #expect(ranges.count == 2)
    #expect(String(text[ranges[0]].characters) == "AlphaBeta")
    #expect(String(text[ranges[1]].characters) == "alpha")
  }

  @Test
  func `query enforces token count and raw length bounds`() {
    let longQuery = (1...12).map { "token\($0)" }.joined(separator: " ")
    let query = ChatSearchQuery(rawQuery: longQuery)
    #expect(query.tokens.count == ChatSearchQuery.maxTokens)

    let huge = String(repeating: "a", count: 300)
    let bounded = ChatSearchQuery(rawQuery: huge)
    #expect(bounded.tokens.first?.count == ChatSearchQuery.maxRawLength)
  }

  @Test
  func `MeshSeq pure and mixed-prose messages match prose only while normalizing snippets`() throws {
    let untitled = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let raw = try MeshSeqCodec.rawPayload(fromText: untitled)
    var titledPayload = Data(raw)
    titledPayload[2] |= 0x10
    let title = "Nokia Tune"
    let titleBytes = Array(title.utf8)
    titledPayload.append(7)
    titledPayload.append(UInt8(titleBytes.count))
    titledPayload.append(contentsOf: titleBytes)
    let titled = MeshSeqCodec.textPrefix + Base91.encode(titledPayload)

    #expect(ChatSearchQuery.normalizeSearchableText(untitled) == "♪")
    #expect(ChatSearchQuery.normalizeSearchableText(titled) == "♪ Nokia Tune")
    #expect(ChatSearchQuery.normalizeSearchableText("Hey @[Alice] check \(untitled)") == "Hey @Alice check ♪")
    #expect(ChatSearchQuery.normalizeSearchableText("Hey @[Alice] check \(titled)") == "Hey @Alice check ♪ Nokia Tune")

    // Pure untitled and titled sequences never match Base91, title, note symbol, or sender.
    #expect(!ChatSearchQuery(rawQuery: "fKAyc7").matches(rawText: untitled, senderName: "Alice"))
    #expect(!ChatSearchQuery(rawQuery: "Alice").matches(rawText: untitled, senderName: "Alice"))
    #expect(!ChatSearchQuery(rawQuery: "Nokia").matches(rawText: titled, senderName: "Alice"))
    #expect(!ChatSearchQuery(rawQuery: "Alice").matches(rawText: titled, senderName: "Alice"))
    #expect(!ChatSearchQuery(rawQuery: "♪").matches(rawText: titled, senderName: "Alice"))

    // Mixed prose matches prose, mentions, and sender, while rejecting Base91, title, and note symbol.
    let mixed = "Hey @[Alice] check \(titled)!"
    #expect(ChatSearchQuery(rawQuery: "check").matches(rawText: mixed, senderName: "Bob"))
    #expect(ChatSearchQuery(rawQuery: "@Alice").matches(rawText: mixed, senderName: "Bob"))
    #expect(ChatSearchQuery(rawQuery: "Bob").matches(rawText: mixed, senderName: "Bob"))
    #expect(!ChatSearchQuery(rawQuery: "fKAyc7").matches(rawText: mixed, senderName: "Bob"))
    #expect(!ChatSearchQuery(rawQuery: "Nokia").matches(rawText: mixed, senderName: "Bob"))
    #expect(!ChatSearchQuery(rawQuery: "♪").matches(rawText: mixed, senderName: "Bob"))
  }
}
