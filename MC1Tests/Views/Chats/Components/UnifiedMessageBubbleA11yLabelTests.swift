import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@MainActor
@Suite("UnifiedMessageBubble accessibility label")
struct UnifiedMessageBubbleA11yLabelTests {
  @Test
  func `incoming message label includes sender, text, and footer fragments`() {
    let message = MessageBubbleTestData.incomingChannel(
      text: "hello world",
      pathNodes: nil,
      regionScope: "NORTHWEST"
    )
    let configuration = MessageBubbleConfiguration(
      showSenderName: true,
      showsIncomingAvatars: false
    )
    let bundle = MessageBubbleTestData.messageItem(
      message: message,
      formattedPath: "A to B to C",
      showIncomingHopCount: true,
      showIncomingRegion: true,
      senderResolution: NodeNameResolution(displayName: "Alice", matchKind: .exact)
    )
    let bubble = UnifiedMessageBubble(
      message: message,
      contactName: "Alice",
      deviceName: "Me",
      configuration: configuration,
      item: bundle.item,
      layout: FragmentLayout(content: bundle.item.content),
      imageResolver: bundle.imageResolver
    )

    let expected = "Alice: hello world"
      + ", \(L10n.Chats.Chats.Message.HopCount.accessibilityLabel(bundle.item.footer.hopCount))"
      + ", \(L10n.Chats.Chats.Message.Path.accessibilityLabel("A to B to C"))"
      + ", \(L10n.Chats.Chats.Message.Region.accessibilityLabel("NORTHWEST"))"
    #expect(bubble.accessibilityMessageLabel == expected)
  }

  @Test
  func `outgoing message label includes status text`() {
    let message = MessageBubbleTestData.outgoingDM(text: "ok", status: .pending)
    let bundle = MessageBubbleTestData.messageItem(message: message)
    let bubble = UnifiedMessageBubble(
      message: message,
      contactName: "Alice",
      deviceName: "Me",
      configuration: .directMessage,
      item: bundle.item,
      layout: FragmentLayout(content: bundle.item.content),
      imageResolver: bundle.imageResolver
    )
    let label = bubble.accessibilityMessageLabel
    #expect(label.contains(L10n.Chats.Chats.Message.Status.sending))
  }

  @Test
  func `fallback sender label includes possible-match disclosure`() {
    let message = MessageBubbleTestData.incomingChannel(text: "hi", senderNodeName: nil)
    let configuration = MessageBubbleConfiguration(
      showSenderName: true,
      showsIncomingAvatars: false
    )
    let bundle = MessageBubbleTestData.messageItem(
      message: message,
      senderResolution: NodeNameResolution(displayName: "Alice", matchKind: .fallback)
    )
    let bubble = UnifiedMessageBubble(
      message: message,
      contactName: "Alice",
      deviceName: "Me",
      configuration: configuration,
      item: bundle.item,
      layout: FragmentLayout(content: bundle.item.content),
      imageResolver: bundle.imageResolver
    )
    let label = bubble.accessibilityMessageLabel
    #expect(label.hasPrefix("Alice: "))
    #expect(label.contains(L10n.Chats.Chats.Message.Sender.possibleMatch))
  }

  @Test
  func `label composition is stable across repeated reads`() {
    let message = MessageBubbleTestData.outgoingDM(text: "stable", status: .sent)
    let bundle = MessageBubbleTestData.messageItem(message: message)
    let bubble = UnifiedMessageBubble(
      message: message,
      contactName: "Bob",
      deviceName: "Me",
      configuration: .directMessage,
      item: bundle.item,
      layout: FragmentLayout(content: bundle.item.content),
      imageResolver: bundle.imageResolver
    )
    let first = bubble.accessibilityMessageLabel
    let second = bubble.accessibilityMessageLabel
    #expect(first == second)
    #expect(first.contains("stable"))
  }

  @Test
  func `a reading speaks the reading`() {
    let stored = "MECP/0/M01"
    let bubble = chatBubble(stored: stored)
    let reading = MECPCatalog.displayText(stored)
    #expect(
      bubble.accessibilityMessageLabel
        == "Alice: \(L10n.Chats.Chats.Message.readingAccessibility(reading))"
    )
  }

  private func chatBubble(stored: String) -> UnifiedMessageBubble {
    let message = MessageBubbleTestData.incomingChannel(
      text: stored,
      pathLength: 0,
      pathNodes: nil
    )
    let bundle = MessageBubbleTestData.messageItem(
      message: message,
      senderResolution: NodeNameResolution(displayName: "Alice", matchKind: .exact)
    )
    return UnifiedMessageBubble(
      message: message,
      contactName: "Alice",
      deviceName: "Me",
      configuration: MessageBubbleConfiguration(
        showSenderName: true,
        showsIncomingAvatars: false
      ),
      item: bundle.item,
      layout: FragmentLayout(content: bundle.item.content),
      imageResolver: bundle.imageResolver
    )
  }

  @Test
  func `MeshSeq accessibility labels speak pure, titled, mixed-prose, translated, and multi-sequence content`() throws {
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

    let pureBubble = chatBubble(stored: untitled)
    #expect(pureBubble.accessibilityMessageLabel == "Alice: \(untitledContent.accessibilityLabel)")
    #expect(!pureBubble.accessibilityMessageLabel.contains("sq1:"))

    let titledBubble = chatBubble(stored: titled)
    #expect(titledBubble.accessibilityMessageLabel == "Alice: \(titledContent.accessibilityLabel)")
    #expect(titledBubble.accessibilityMessageLabel.contains("Traveler"))

    let multiBubble = chatBubble(stored: "Listen \(untitled) and \(titled)")
    #expect(multiBubble.accessibilityMessageLabel == "Alice: Listen and, \(untitledContent.accessibilityLabel), \(titledContent.accessibilityLabel)")
    #expect(!multiBubble.accessibilityMessageLabel.contains("sq1:"))

    let translatedMsg = MessageBubbleTestData.incomingChannel(text: "Hör zu \(titled)", pathLength: 0, pathNodes: nil)
    let parsed = MeshSeqCodec.parsedSequenceMessage(from: translatedMsg.text)
    let translatedInputs = MessageBuildInputs(
      messageID: translatedMsg.id,
      previewState: .idle,
      loadedPreview: nil,
      cachedURL: nil,
      isInlineImageURL: false,
      hasInlineImageRef: false,
      hasPreviewImageRef: false,
      hasPreviewIconRef: false,
      imageIsGIF: false,
      formattedText: nil,
      baseColor: .incoming,
      formattedPath: nil,
      senderResolution: NodeNameResolution(displayName: "Alice", matchKind: .exact),
      showTimestamp: false,
      showDirectionGap: false,
      showSenderName: true,
      showNewMessagesDivider: false,
      translation: MessageTranslationChrome(
        phase: .showing(translatedText: "Listen", targetLanguageCode: "en"),
        sourceLanguageCode: "de"
      ),
      parsedMeshSeq: parsed
    )
    let translatedEnv = EnvInputs(
      autoPlayGIFs: true,
      showIncomingPath: false,
      showIncomingHopCount: false,
      showIncomingRegion: false,
      showIncomingHeardCount: false,
      showIncomingSendTime: false,
      previewsEnabled: false,
      isHighContrast: false,
      isDark: false,
      mapBasemapIsDark: false,
      showMapPreviews: true,
      isOffline: false,
      currentUserName: "Me",
      themeID: "default",
      contentSizeCategory: EnvInputs.defaultContentSizeCategory,
      preferredLanguageCode: EnvInputs.defaultPreferredLanguageCode
    )
    let translatedItem = MessageFragmentBuilder.makeItem(
      for: translatedMsg,
      inputs: translatedInputs,
      envInputs: translatedEnv
    )
    let translatedBubble = UnifiedMessageBubble(
      message: translatedMsg,
      contactName: "Alice",
      deviceName: "Me",
      configuration: MessageBubbleConfiguration(showSenderName: true, showsIncomingAvatars: false),
      item: translatedItem,
      layout: FragmentLayout(content: translatedItem.content),
      imageResolver: { _ in nil }
    )
    #expect(
      translatedBubble.accessibilityMessageLabel
        == "Alice: \(L10n.Chats.Chats.Message.translatedAccessibility("Listen")), \(titledContent.accessibilityLabel)"
    )
  }
}
