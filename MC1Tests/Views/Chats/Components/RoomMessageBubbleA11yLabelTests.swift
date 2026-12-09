import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@MainActor
@Suite("RoomMessageBubble accessibility label")
struct RoomMessageBubbleA11yLabelTests {
  @Test(arguments: ["im3:g/5WjAL`NA", "im4:AAAAA", "im5:unknown"])
  func `MCOimg messages announce their localized content`(_ text: String) throws {
    let message = RoomMessageDTO(sessionID: UUID(), authorKeyPrefix: Data([0xAA]),
                                 authorName: "Alice", text: text, timestamp: 100)
    let content = try #require(MCOImageCodec.content(from: text))
    let bubble = RoomMessageBubble(message: message, showTimestamp: false, showSenderName: false, showAvatar: true)
    #expect(bubble.accessibilityMessageLabel == "Alice: " + content.accessibilityLabel)
    #expect(!bubble.accessibilityMessageLabel.contains(text))
  }

  @Test
  func `incoming follow-up label still includes the author`() {
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0xAA]),
      authorName: "Alice",
      text: "follow up",
      timestamp: 100
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: false,
      showAvatar: true
    )

    #expect(bubble.accessibilityMessageLabel == "Alice: follow up")
  }

  @Test
  func `a reading speaks the reading`() {
    let stored = "MECP/0/M01"
    let bubble = roomBubble(stored: stored)
    let reading = MECPCatalog.displayText(stored)
    #expect(
      bubble.accessibilityMessageLabel
        == "Alice: \(L10n.Chats.Chats.Message.readingAccessibility(reading))"
    )
  }

  private func roomBubble(stored: String) -> RoomMessageBubble {
    RoomMessageBubble(
      message: RoomMessageDTO(
        sessionID: UUID(),
        authorKeyPrefix: Data([0xAA]),
        authorName: "Alice",
        text: stored,
        timestamp: 100
      ),
      showTimestamp: false,
      showSenderName: true,
      showAvatar: true
    )
  }

  @Test
  func `incoming cluster-start announces the author once`() {
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0xAA]),
      authorName: "Alice",
      text: "hello",
      timestamp: 100
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: true,
      showAvatar: true
    )

    #expect(bubble.accessibilityMessageLabel == "Alice: hello")
    #expect(bubble.accessibilityMessageLabel.components(separatedBy: "Alice").count == 2)
  }

  @Test
  func `outgoing label includes status once`() {
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x42]),
      authorName: "Me",
      text: "hello",
      timestamp: 100,
      isFromSelf: true,
      status: .sent
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: false,
      showAvatar: false
    )
    #expect(bubble.accessibilityMessageLabel == "hello, \(message.accessibilityStatusLabel)")
    let statusCount = bubble.accessibilityMessageLabel.components(separatedBy: message.accessibilityStatusLabel).count
    #expect(statusCount == 2)
  }

  @Test
  func `failed outgoing exposes a retry accessibility action`() {
    var retried = false
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x42]),
      authorName: "Me",
      text: "hello",
      timestamp: 100,
      isFromSelf: true,
      status: .failed
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: false,
      showAvatar: false,
      onRetry: { retried = true }
    )
    #expect(bubble.accessibilityShowsRetryAction)
    bubble.performAccessibilityRetry()
    #expect(retried)
  }

  @Test
  func `sent outgoing does not expose a retry accessibility action`() {
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0x42]),
      authorName: "Me",
      text: "hello",
      timestamp: 100,
      isFromSelf: true,
      status: .sent
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: false,
      showAvatar: false,
      onRetry: {}
    )
    #expect(!bubble.accessibilityShowsRetryAction)
  }

  @Test
  func `https body text yields a named open-link action`() {
    let message = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0xAA]),
      authorName: "Alice",
      text: "see https://example.com",
      timestamp: 100
    )
    let bubble = RoomMessageBubble(
      message: message,
      showTimestamp: false,
      showSenderName: true,
      showAvatar: true
    )
    let formatted = MessageText.buildFormattedText(
      text: message.text,
      isOutgoing: false,
      currentUserName: nil,
      isHighContrast: false,
      outgoingTextColor: .white,
      hashtagColor: .blue,
      identityGamut: IdentityGamut(
        hueAnchors: [18, 25, 44, 77, 120, 180, 215, 255, 307, 343],
        saturation: 0.45...0.70
      ),
      identityBackgroundLuminances: [0.2, 0.8]
    ).text
    let actions = bubble.accessibilityLinkActions(formatted: formatted)
    #expect(actions.contains { $0.url.host() == "example.com" })
    #expect(actions.contains { $0.name == L10n.Chats.Chats.Message.Action.openWebLink("example.com") })
  }

  @Test
  func `MeshSeq room bubbles speak pure, titled, mixed-prose, translated, and multi-sequence content`() throws {
    let untitled = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let raw = try MeshSeqCodec.rawPayload(fromText: untitled)
    var titledPayload = Data(raw)
    titledPayload[2] |= 0x10
    let titleBytes = Array("Traveler".utf8)
    titledPayload.append(7)
    titledPayload.append(UInt8(titleBytes.count))
    titledPayload.append(contentsOf: titleBytes)
    let titled = MeshSeqCodec.textPrefix + Base91.encode(titledPayload)

    let untitledContent = try #require(MeshSeqCodec.content(from: untitled))
    let titledContent = try #require(MeshSeqCodec.content(from: titled))

    let pureBubble = roomBubble(stored: untitled)
    #expect(pureBubble.accessibilityMessageLabel == "Alice: \(untitledContent.accessibilityLabel)")
    #expect(!pureBubble.accessibilityMessageLabel.contains("sq1:"))

    let titledBubble = roomBubble(stored: titled)
    #expect(titledBubble.accessibilityMessageLabel == "Alice: \(titledContent.accessibilityLabel)")
    #expect(titledBubble.accessibilityMessageLabel.contains("Traveler"))

    let multiBubble = roomBubble(stored: "Listen \(untitled) and \(titled)")
    #expect(multiBubble.accessibilityMessageLabel == "Alice: Listen and, \(untitledContent.accessibilityLabel), \(titledContent.accessibilityLabel)")

    let translatedMsg = RoomMessageDTO(
      sessionID: UUID(),
      authorKeyPrefix: Data([0xAA]),
      authorName: "Alice",
      text: "Hör zu \(titled)",
      timestamp: 100
    )
    let parsed = MeshSeqCodec.parsedSequenceMessage(from: translatedMsg.text)
    let translatedBubble = RoomMessageBubble(
      message: translatedMsg,
      showTimestamp: false,
      showSenderName: true,
      showAvatar: true,
      translation: MessageTranslationChrome(
        phase: .showing(translatedText: "Listen", targetLanguageCode: "en"),
        sourceLanguageCode: "de"
      ),
      meshSeqs: parsed?.contents ?? [],
      proseText: parsed?.proseText
    )
    #expect(
      translatedBubble.accessibilityMessageLabel
        == "Alice: \(L10n.Chats.Chats.Message.translatedAccessibility("Listen")), \(titledContent.accessibilityLabel)"
    )
  }
}
