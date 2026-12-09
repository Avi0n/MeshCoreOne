import Foundation
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing

@Suite("MessageFragmentBuilder")
@MainActor
struct MessageFragmentBuilderTests {
  @Test
  func `plain text produces a single text fragment`() {
    let message = makeMessage(text: "hello")
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.content.count == 1)
    guard case let .text(text) = item.content[0] else {
      Issue.record("expected .text fragment")
      return
    }
    #expect(text.raw == "hello")
  }

  @Test
  func `translation chrome copies onto the payload and leaves raw original`() {
    let original = "Guten Morgen, wie geht es dir heute?"
    let message = makeMessage(text: original)
    let offer = MessageFragmentBuilder.makeItem(
      for: message,
      inputs: makeInputs(
        messageID: message.id,
        translation: MessageTranslationChrome(phase: .offer, sourceLanguageCode: "de")
      ),
      envInputs: makeEnvInputs()
    )
    let showing = MessageFragmentBuilder.makeItem(
      for: message,
      inputs: makeInputs(
        messageID: message.id,
        translation: MessageTranslationChrome(
          phase: .showing(translatedText: "Hello", targetLanguageCode: "en"),
          sourceLanguageCode: "de"
        )
      ),
      envInputs: makeEnvInputs()
    )
    let none = MessageFragmentBuilder.makeItem(
      for: message,
      inputs: makeInputs(messageID: message.id, translation: nil),
      envInputs: makeEnvInputs()
    )
    guard case let .text(offerPayload) = offer.content[0],
          case let .text(showingPayload) = showing.content[0],
          case let .text(nonePayload) = none.content[0] else {
      Issue.record("expected .text fragment")
      return
    }
    #expect(offerPayload.raw == original)
    #expect(offerPayload.translation?.phase == .offer)
    #expect(showingPayload.raw == original)
    #expect(
      showingPayload.translation?.phase
        == .showing(translatedText: "Hello", targetLanguageCode: "en")
    )
    #expect(nonePayload.raw == original)
    #expect(nonePayload.translation == nil)
    #expect(offer != showing)
    #expect(offer != none)
    #expect(showing != none)
  }

  @Test
  func `reaction summary appears after the text fragment`() {
    let message = makeMessage(text: "hi", reactionSummary: "👍:1")
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.content.count == 2)
    guard case .text = item.content[0] else {
      Issue.record("expected .text fragment at index 0")
      return
    }
    guard case let .reactionSummary(summary) = item.content[1] else {
      Issue.record("expected .reactionSummary fragment at index 1")
      return
    }
    #expect(summary == "👍:1")
  }

  @Test
  func `channel MCOimg keeps a stored reaction summary`() {
    let message = makeMessage(text: "im4:pixel", reactionSummary: "👍:1", channelIndex: 0, contactID: nil)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: makeInputs(messageID: message.id), envInputs: makeEnvInputs())
    #expect(item.content.map(Self.kind(of:)) == [.mcoImage, .reactionSummary])
  }

  @Test
  func `direct MCOimg keeps a stored reaction summary`() {
    let message = makeMessage(text: "im4:pixel", reactionSummary: "👍:1")
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: makeInputs(messageID: message.id), envInputs: makeEnvInputs())
    #expect(item.content.map(Self.kind(of:)) == [.mcoImage, .reactionSummary])
  }

  /// Adding a reaction must flip `MessageItem.hashValue` so the diffable
  /// data source reloads the cell. Without this, an in-progress reaction
  /// add would not visibly update until another property (status, etc.)
  /// changes. Covers the rebuild-trigger contract for the reaction path.
  @Test
  func `adding a reaction flips the item hash`() {
    let messageID = UUID()
    let messageWithoutReaction = makeMessage(id: messageID, text: "hi")
    let messageWithReaction = makeMessage(id: messageID, text: "hi", reactionSummary: "👍:1")
    let inputs = makeInputs(messageID: messageID)
    let itemA = MessageFragmentBuilder.makeItem(for: messageWithoutReaction, inputs: inputs, envInputs: makeEnvInputs())
    let itemB = MessageFragmentBuilder.makeItem(for: messageWithReaction, inputs: inputs, envInputs: makeEnvInputs())
    #expect(itemA.hashValue != itemB.hashValue)
    #expect(itemA != itemB)
  }

  @Test
  func `malware warning replaces preview and inline image fragments`() {
    let message = makeMessage(text: "click me")
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .malwareWarning,
      cachedURL: URL(string: "https://bad.example"),
      hasCachedURLEntry: true
    )
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(kinds == [.text, .malwareWarning])
  }

  /// An image-extension URL routes to the inline-image fragment when
  /// `isInlineImageURL` is set; the builder consumes the precomputed decision
  /// rather than re-classifying the URL by extension at build time. The master
  /// toggle (`previewsEnabled`) now gates both fragment kinds.
  @Test
  func `image url with isInlineImageURL true routes to inline image`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/cat.jpg"))
    let inputs = makeInputs(
      messageID: message.id,
      cachedURL: url,
      isInlineImageURL: true,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true)
    )
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(kinds.contains(.inlineImage))
    #expect(!kinds.contains(.linkPreview))
  }

  /// Master off: an image URL yields neither an inline-image nor a link-preview
  /// fragment; the single `previewsEnabled` gate governs both.
  @Test
  func `link content off suppresses inline image and link preview for image url`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/cat.jpg"))
    let inputs = makeInputs(
      messageID: message.id,
      cachedURL: url,
      isInlineImageURL: true,
      previewsEnabled: false
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: false)
    )
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(!kinds.contains(.inlineImage))
    #expect(!kinds.contains(.linkPreview))
  }

  /// Master off: a non-image URL yields no link-preview fragment.
  @Test
  func `link content off suppresses link preview for non image url`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/page"))
    let inputs = makeInputs(
      messageID: message.id,
      cachedURL: url,
      isInlineImageURL: false,
      previewsEnabled: false
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: false)
    )
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(!kinds.contains(.linkPreview))
  }

  /// Master on: a non-image URL routes to a link preview.
  @Test
  func `link content on routes non image url to link preview`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/page"))
    let inputs = makeInputs(
      messageID: message.id,
      cachedURL: url,
      isInlineImageURL: false,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true)
    )
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(kinds.contains(.linkPreview))
    #expect(!kinds.contains(.inlineImage))
  }

  /// Master on + scope-off parked state: an image URL whose preview state is
  /// `.disabled` emits an inline-image fragment carrying `.disabled(url)`,
  /// the tap-to-load placeholder, parallel to a card's `.disabled` mode.
  @Test
  func `disabled preview state yields disabled inline image`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/cat.jpg"))
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .disabled,
      cachedURL: url,
      isInlineImageURL: true,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true)
    )
    guard case let .inlineImage(inlineImage) = item.content.first(where: { Self.kind(of: $0) == .inlineImage }) else {
      Issue.record("expected an inline-image fragment")
      return
    }
    #expect(inlineImage.state == .disabled(url))
  }

  /// The content-type fallback's routing effect: a page-serving image URL
  /// (`isInlineImageURL: false`) reroutes from inline image to link preview,
  /// where the page's own `og:image` loads. Verifies the builder honors the
  /// override instead of classifying by extension.
  @Test
  func `page serving image url reroutes to link preview`() throws {
    let message = makeMessage(text: "see")
    let url = try #require(URL(string: "https://example.com/cat.jpg"))
    let inputs = makeInputs(
      messageID: message.id,
      cachedURL: url,
      isInlineImageURL: false,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true)
    )
    let kinds: [FragmentKind] = item.content.map(Self.kind(of:))
    #expect(kinds.contains(.linkPreview))
    #expect(!kinds.contains(.inlineImage))
  }

  @Test
  func `legacy link preview surfaces with persisted fields when state is idle`() {
    let message = makeMessage(
      text: "see",
      linkPreviewURL: "https://example.com",
      linkPreviewTitle: "Example"
    )
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .idle,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true))
    guard case let .linkPreview(state) = item.content.last,
          case let .legacy(url, title, _, _) = state.mode else {
      Issue.record("expected .legacy preview")
      return
    }
    #expect(url.absoluteString == "https://example.com")
    #expect(title == "Example")
  }

  @Test
  func `legacy link preview carries image reference when inputs say so`() {
    let message = makeMessage(
      text: "see",
      linkPreviewURL: "https://example.com",
      linkPreviewTitle: "Example"
    )
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .idle,
      hasPreviewImageRef: true,
      previewsEnabled: true
    )
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs(previewsEnabled: true))
    guard case let .linkPreview(state) = item.content.last,
          case let .legacy(_, _, imageRef, _) = state.mode else {
      Issue.record("expected .legacy preview")
      return
    }
    #expect(imageRef == ImageReference(cacheKey: message.id, role: .linkPreviewImage))
  }

  @Test
  func `same inputs produce equal items and equal hashes`() {
    let message = makeMessage(text: "hello")
    let inputs = makeInputs(messageID: message.id)
    let a = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    let b = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(a == b)
    #expect(a.hashValue == b.hashValue)
  }

  @Test
  func `shouldRequestPreviewFetch is true on idle with URL and no legacy fields`() {
    let message = makeMessage(text: "hi")
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .idle,
      cachedURL: URL(string: "https://example.com"),
      hasCachedURLEntry: true
    )
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.shouldRequestPreviewFetch == true)
  }

  @Test
  func `shouldRequestPreviewFetch is false on legacy message`() {
    let message = makeMessage(text: "hi", linkPreviewURL: "https://example.com")
    let inputs = makeInputs(
      messageID: message.id,
      previewState: .idle,
      cachedURL: URL(string: "https://example.com"),
      hasCachedURLEntry: true
    )
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.shouldRequestPreviewFetch == false)
  }

  @Test
  func `envelope captures containsSelfMention from message`() {
    let message = makeMessage(text: "hi", containsSelfMention: true)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.envelope.containsSelfMention == true)
  }

  @Test
  func `envelope captures mentionSeen from message`() {
    let message = makeMessage(text: "hi", containsSelfMention: true, mentionSeen: true)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.envelope.mentionSeen == true)
  }

  @Test
  func `envelope date is the message send time, not its drain time`() {
    // A drained backlog row sent three days before it was received. The centered
    // divider is the sole time surface, so it must read send time — otherwise a
    // days-old message gets relabeled "Today" at the block's delivery time.
    let drainTime = Self.referenceDate
    let sendTime = Self.referenceDate.addingTimeInterval(-3 * 24 * 60 * 60)
    let message = MessageDTO(
      id: UUID(),
      radioID: Self.radioID,
      contactID: Self.contactID,
      channelIndex: nil,
      text: "older message just arrived",
      timestamp: UInt32(sendTime.timeIntervalSince1970),
      createdAt: drainTime,
      direction: .incoming,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())

    #expect(item.envelope.date == message.senderDate)
    #expect(message.senderDate != message.date, "test must distinguish send time from drain time")
  }

  @Test
  func `footer captures heardRepeats from message`() {
    let message = makeMessage(text: "hi", heardRepeats: 3)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.footer.heardRepeats == 3)
  }

  @Test
  func `footer captures retryAttempt from message`() {
    let message = makeMessage(text: "hi", retryAttempt: 2)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.footer.retryAttempt == 2)
  }

  @Test
  func `footer captures maxRetryAttempts from message`() {
    let message = makeMessage(text: "hi", maxRetryAttempts: 5)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(item.footer.maxRetryAttempts == 5)
  }

  // MARK: - Incoming send time

  @Test
  func `footer shows send time on incoming message`() {
    let wire: UInt32 = 1_700_000_000
    let message = makeIncomingMessage(timestamp: wire)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs()
    )
    #expect(item.footer.sendTimeToShow == Date(timeIntervalSince1970: TimeInterval(wire)))
    #expect(item.footer.sendTimeWasCorrected == false)
  }

  @Test
  func `footer shows send time regardless of the legacy showIncomingSendTime flag`() {
    let wire: UInt32 = 1_700_000_000
    let message = makeIncomingMessage(timestamp: wire)
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(showIncomingSendTime: false)
    )
    #expect(item.footer.sendTimeToShow == Date(timeIntervalSince1970: TimeInterval(wire)))
  }

  @Test
  func `footer shows send time on outgoing messages`() {
    let message = makeMessage(text: "hi") // outgoing by default
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs()
    )
    #expect(item.footer.sendTimeToShow == message.senderDate)
  }

  @Test
  func `footer send time uses the corrected value and flags correction`() {
    let rawWire: UInt32 = 100 // sender's skewed clock, surfaced only in the info sheet
    let corrected: UInt32 = 1_700_000_000 // value the app substituted for ordering
    let message = makeIncomingMessage(
      timestamp: corrected, senderTimestamp: rawWire, timestampCorrected: true
    )
    let inputs = makeInputs(messageID: message.id)
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: inputs, envInputs: makeEnvInputs(showIncomingSendTime: true)
    )
    #expect(item.footer.sendTimeToShow == Date(timeIntervalSince1970: TimeInterval(corrected)))
    #expect(item.footer.sendTimeWasCorrected == true)
  }

  @Test
  func `footer does not flag correction on an incoming datagram MCOimg`() {
    var message = makeIncomingMessage(
      timestamp: 1_700_000_000, senderTimestamp: 0, timestampCorrected: true
    )
    message.channelIndex = 0
    message.text = "im4:pixel"
    let item = MessageFragmentBuilder.makeItem(
      for: message, inputs: makeInputs(messageID: message.id), envInputs: makeEnvInputs()
    )
    #expect(item.footer.sendTimeWasCorrected == false)
  }

  // MARK: - Hash propagation regression

  @Test
  func `previewState change flips the item hash`() throws {
    let messageID = UUID()
    let message = makeMessage(id: messageID, text: "hi")
    let url = try #require(URL(string: "https://example.com"))
    let idle = makeInputs(
      messageID: messageID,
      previewState: .idle,
      cachedURL: url,
      previewsEnabled: true
    )
    let loaded = makeInputs(
      messageID: messageID,
      previewState: .loaded,
      cachedURL: url,
      previewsEnabled: true
    )
    let env = makeEnvInputs(previewsEnabled: true)
    let a = MessageFragmentBuilder.makeItem(for: message, inputs: idle, envInputs: env)
    let b = MessageFragmentBuilder.makeItem(for: message, inputs: loaded, envInputs: env)
    #expect(a.hashValue != b.hashValue)
  }

  @Test
  func `loadedPreview change flips the item hash`() {
    let messageID = UUID()
    let message = makeMessage(id: messageID, text: "hi")
    let preview = LinkPreviewDataDTO(
      url: "https://example.com",
      title: "Example",
      fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let withoutPreview = makeInputs(
      messageID: messageID,
      previewState: .loaded,
      previewsEnabled: true
    )
    let withPreview = makeInputs(
      messageID: messageID,
      previewState: .loaded,
      loadedPreview: preview,
      previewsEnabled: true
    )
    let env = makeEnvInputs(previewsEnabled: true)
    let a = MessageFragmentBuilder.makeItem(for: message, inputs: withoutPreview, envInputs: env)
    let b = MessageFragmentBuilder.makeItem(for: message, inputs: withPreview, envInputs: env)
    #expect(a.hashValue != b.hashValue)
  }

  // MARK: - Preview fetch task identity

  /// `previewFetchTaskID` must be message-scoped so the bubble's fetch
  /// `.task(id:)` produces an edge when a reused `UIHostingConfiguration` cell
  /// moves from one fetch-wanting message to another. Keying on the bare
  /// `shouldRequestPreviewFetch` flag collides (`true` equals `true`) and
  /// strands the second message's fetch until the chat is re-entered.
  @Test
  func `preview fetch task id is distinct per fetch-wanting message`() throws {
    let url = try #require(URL(string: "https://example.com"))
    let env = makeEnvInputs(previewsEnabled: true)
    let messageA = makeMessage(text: "see https://example.com")
    let messageB = makeMessage(text: "also https://example.com")
    let inputsA = makeInputs(messageID: messageA.id, previewState: .idle, cachedURL: url, previewsEnabled: true)
    let inputsB = makeInputs(messageID: messageB.id, previewState: .idle, cachedURL: url, previewsEnabled: true)
    let itemA = MessageFragmentBuilder.makeItem(for: messageA, inputs: inputsA, envInputs: env)
    let itemB = MessageFragmentBuilder.makeItem(for: messageB, inputs: inputsB, envInputs: env)

    #expect(itemA.shouldRequestPreviewFetch)
    #expect(itemB.shouldRequestPreviewFetch)
    // The bare flag collides across the two messages; the task id does not.
    #expect(itemA.shouldRequestPreviewFetch == itemB.shouldRequestPreviewFetch)
    #expect(itemA.previewFetchTaskID == itemA.id)
    #expect(itemB.previewFetchTaskID == itemB.id)
    #expect(itemA.previewFetchTaskID != itemB.previewFetchTaskID)
  }

  /// No fetch wanted means a nil task id, and the idle-to-loading transition
  /// flips the id so a same-cell reconfigure still re-runs the task once.
  @Test
  func `preview fetch task id is nil when no fetch is wanted`() throws {
    let messageID = UUID()
    let message = makeMessage(id: messageID, text: "hi")
    let url = try #require(URL(string: "https://example.com"))
    let env = makeEnvInputs(previewsEnabled: true)
    let idle = makeInputs(messageID: messageID, previewState: .idle, cachedURL: url, previewsEnabled: true)
    let loading = makeInputs(messageID: messageID, previewState: .loading, cachedURL: url, previewsEnabled: true)
    let noURL = makeInputs(messageID: messageID, previewState: .idle, previewsEnabled: true)

    let idleItem = MessageFragmentBuilder.makeItem(for: message, inputs: idle, envInputs: env)
    let loadingItem = MessageFragmentBuilder.makeItem(for: message, inputs: loading, envInputs: env)
    let noURLItem = MessageFragmentBuilder.makeItem(for: message, inputs: noURL, envInputs: env)

    #expect(idleItem.previewFetchTaskID == messageID)
    #expect(loadingItem.previewFetchTaskID == nil)
    #expect(noURLItem.previewFetchTaskID == nil)
  }

  @Test(arguments: hashFlipScenarios)
  func `MessageDTO field change flips the item hash`(scenario: HashFlipScenario) {
    let messageID = UUID()
    let inputs = makeInputs(messageID: messageID)
    let env = makeEnvInputs()
    let a = MessageFragmentBuilder.makeItem(
      for: makeMessageVariant(id: messageID, factor: scenario.factorA),
      inputs: inputs,
      envInputs: env
    )
    let b = MessageFragmentBuilder.makeItem(
      for: makeMessageVariant(id: messageID, factor: scenario.factorB),
      inputs: inputs,
      envInputs: env
    )
    #expect(a.hashValue != b.hashValue, "\(scenario.name) change must flip the item hash")
  }

  nonisolated static let hashFlipScenarios: [HashFlipScenario] = [
    HashFlipScenario(name: "heardRepeats", factorA: .heardRepeats(0), factorB: .heardRepeats(3)),
    HashFlipScenario(name: "retryAttempt", factorA: .retryAttempt(0), factorB: .retryAttempt(1)),
    HashFlipScenario(name: "maxRetryAttempts", factorA: .maxRetryAttempts(3), factorB: .maxRetryAttempts(5)),
    HashFlipScenario(name: "status", factorA: .status(.sent), factorB: .status(.delivered)),
    HashFlipScenario(name: "containsSelfMention", factorA: .containsSelfMention(false), factorB: .containsSelfMention(true)),
    HashFlipScenario(name: "mentionSeen", factorA: .mentionSeen(false), factorB: .mentionSeen(true)),
  ]

  struct HashFlipScenario: CustomStringConvertible {
    let name: String
    let factorA: HashFlipFactor
    let factorB: HashFlipFactor
    var description: String {
      name
    }
  }

  enum HashFlipFactor {
    case heardRepeats(Int)
    case retryAttempt(Int)
    case maxRetryAttempts(Int)
    case status(MessageStatus)
    case containsSelfMention(Bool)
    /// Implies `containsSelfMention: true` so the hash distinction is the
    /// `mentionSeen` flag alone.
    case mentionSeen(Bool)
  }

  private func makeMessageVariant(id: UUID, factor: HashFlipFactor) -> MessageDTO {
    switch factor {
    case let .heardRepeats(value):
      makeMessage(id: id, heardRepeats: value)
    case let .retryAttempt(value):
      makeMessage(id: id, retryAttempt: value)
    case let .maxRetryAttempts(value):
      makeMessage(id: id, maxRetryAttempts: value)
    case let .status(value):
      makeMessage(id: id, status: value)
    case let .containsSelfMention(value):
      makeMessage(id: id, containsSelfMention: value)
    case let .mentionSeen(value):
      makeMessage(id: id, containsSelfMention: true, mentionSeen: value)
    }
  }

  // MARK: - Helpers

  private static let radioID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
  private static let contactID = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
  private static let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)

  private func makeMessage(
    id: UUID = UUID(),
    text: String = "hello",
    status: MessageStatus = .sent,
    reactionSummary: String? = nil,
    channelIndex: UInt8? = nil,
    contactID: UUID? = Self.contactID,
    linkPreviewURL: String? = nil,
    linkPreviewTitle: String? = nil,
    heardRepeats: Int = 0,
    retryAttempt: Int = 0,
    maxRetryAttempts: Int = 0,
    containsSelfMention: Bool = false,
    mentionSeen: Bool = false
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: Self.radioID,
      contactID: contactID,
      channelIndex: channelIndex,
      text: text,
      timestamp: UInt32(Self.referenceDate.timeIntervalSince1970),
      createdAt: Self.referenceDate,
      direction: .outgoing,
      status: status,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: heardRepeats,
      retryAttempt: retryAttempt,
      maxRetryAttempts: maxRetryAttempts,
      linkPreviewURL: linkPreviewURL,
      linkPreviewTitle: linkPreviewTitle,
      containsSelfMention: containsSelfMention,
      mentionSeen: mentionSeen,
      reactionSummary: reactionSummary
    )
  }

  private func makeIncomingMessage(
    timestamp: UInt32,
    senderTimestamp: UInt32? = nil,
    timestampCorrected: Bool = false
  ) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: Self.radioID,
      contactID: Self.contactID,
      channelIndex: nil,
      text: "hi",
      timestamp: timestamp,
      createdAt: Self.referenceDate,
      direction: .incoming,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      timestampCorrected: timestampCorrected,
      senderTimestamp: senderTimestamp
    )
  }

  private func makeEnvInputs(
    autoPlayGIFs: Bool = true,
    showIncomingPath: Bool = false,
    showIncomingHopCount: Bool = false,
    showIncomingRegion: Bool = false,
    showIncomingSendTime: Bool = false,
    previewsEnabled: Bool = false,
    isHighContrast: Bool = false,
    isDark: Bool = false,
    mapBasemapIsDark: Bool = false,
    showMapPreviews: Bool = true,
    isOffline: Bool = false,
    currentUserName: String = "Me",
    translationOffersEnabled: Bool = true
  ) -> EnvInputs {
    EnvInputs(
      autoPlayGIFs: autoPlayGIFs,
      showIncomingPath: showIncomingPath,
      showIncomingHopCount: showIncomingHopCount,
      showIncomingRegion: showIncomingRegion,
      showIncomingHeardCount: false,
      showIncomingSendTime: showIncomingSendTime,
      previewsEnabled: previewsEnabled,
      isHighContrast: isHighContrast,
      isDark: isDark,
      mapBasemapIsDark: mapBasemapIsDark,
      showMapPreviews: showMapPreviews,
      isOffline: isOffline,
      currentUserName: currentUserName,
      themeID: "default",
      contentSizeCategory: EnvInputs.defaultContentSizeCategory,
      preferredLanguageCode: EnvInputs.defaultPreferredLanguageCode,
      translationOffersEnabled: translationOffersEnabled
    )
  }

  @Test
  func `A coordinate in build inputs emits a mapPreview fragment`() {
    let message = MessageFragmentBuilderFixtures.makeMessage(text: "Meet at 37.7749, -122.4194")
    let inputs = MessageFragmentBuilderFixtures.makeInputs(
      for: message,
      mapPreviewLatitude: 37.7749,
      mapPreviewLongitude: -122.4194,
      isMapPreviewReady: true
    )
    let chromeOnly = MessageFragmentBuilder.makeItem(
      for: message,
      inputs: inputs,
      envInputs: makeEnvInputs(isDark: true, mapBasemapIsDark: false)
    )
    let basemapDark = MessageFragmentBuilder.makeItem(
      for: message,
      inputs: inputs,
      envInputs: makeEnvInputs(isDark: true, mapBasemapIsDark: true)
    )

    guard case let .mapPreview(chromeState) = chromeOnly.content.last,
          case let .mapPreview(basemapState) = basemapDark.content.last else {
      Issue.record("expected a trailing mapPreview fragment")
      return
    }
    #expect(chromeState.latitude == 37.7749)
    #expect(chromeState.longitude == -122.4194)
    #expect(chromeState.isDark == false)
    #expect(chromeState.isReady == true)
    #expect(basemapState.isDark == true)
  }

  @Test
  func `No coordinate means no mapPreview fragment`() {
    let message = MessageFragmentBuilderFixtures.makeMessage(text: "no coordinates here")
    let inputs = MessageFragmentBuilderFixtures.makeInputs(for: message)
    let item = MessageFragmentBuilder.makeItem(for: message, inputs: inputs, envInputs: makeEnvInputs())
    #expect(!item.content.contains { if case .mapPreview = $0 { true } else { false } })
  }

  @Test
  func `mixed-prose single and multi MeshSeq emit prose text and stacked sequence fragments without Base91 in text`() async {
    let song = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let single = MessageFragmentBuilderFixtures.makeMessage(text: "listen \(song) now")
    let singleItem = MessageFragmentBuilder.makeItem(
      for: single,
      inputs: MessageFragmentBuilderFixtures.makeInputs(for: single),
      envInputs: makeEnvInputs()
    )
    #expect(singleItem.content.map(Self.kind(of:)) == [.text, .meshSeq])
    if case let .text(payload) = singleItem.content[0] {
      #expect(payload.raw == "listen now")
      #expect(!payload.raw.contains("sq1:"))
    }

    let double = MessageFragmentBuilderFixtures.makeMessage(text: "first \(song) then \(song)!")
    let doubleItem = MessageFragmentBuilder.makeItem(
      for: double,
      inputs: MessageFragmentBuilderFixtures.makeInputs(for: double),
      envInputs: makeEnvInputs()
    )
    #expect(doubleItem.content.map(Self.kind(of:)) == [.text, .meshSeq, .meshSeq])

    // precomputeOffMain must cache stripped prose formatting rather than raw Base91.
    let bakeState = ChatMessageBakeState()
    await bakeState.precomputeOffMain(for: [single], envInputs: makeEnvInputs(), priority: .userInitiated)
    let buildInputs = bakeState.makeBuildInputs(
      for: single,
      previous: nil,
      next: nil,
      envInputs: makeEnvInputs(),
      senderTables: .empty
    )
    let rendered = String((buildInputs.formattedText ?? AttributedString()).characters)
    #expect(rendered == "listen now")
    #expect(!rendered.contains("sq1:"))
  }

  @Test
  func `precomputeOffMain skips incoming pure sequences and strips sq1: before language detection`() async {
    let song = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let makeIncoming: (String) -> MessageDTO = { text in
      MessageDTO(
        id: UUID(),
        radioID: Self.radioID,
        contactID: Self.contactID,
        channelIndex: nil,
        text: text,
        timestamp: 1000,
        createdAt: Self.referenceDate,
        direction: .incoming,
        status: .delivered,
        textType: .plain,
        ackCode: nil,
        pathLength: 0,
        snr: nil,
        senderKeyPrefix: nil,
        senderNodeName: nil,
        isRead: true,
        replyToID: nil,
        roundTripTime: nil,
        heardRepeats: 0,
        retryAttempt: 0,
        maxRetryAttempts: 0
      )
    }
    let incomingPure = makeIncoming(song)
    let incomingMixed = makeIncoming("Guten Morgen, wie geht es dir heute? \(song)")

    let bakeState = ChatMessageBakeState()
    await bakeState.precomputeOffMain(
      for: [incomingPure, incomingMixed],
      envInputs: makeEnvInputs(translationOffersEnabled: true),
      priority: .userInitiated
    )

    #expect(bakeState.detectedLanguages[incomingPure.id] == nil)
    #expect(bakeState.detectedLanguages[incomingMixed.id] == .identified(languageCode: "de"))
  }

  private func makeInputs(
    messageID: UUID,
    previewState: PreviewLoadState = .idle,
    loadedPreview: LinkPreviewDataDTO? = nil,
    cachedURL: URL? = nil,
    isInlineImageURL: Bool = false,
    hasCachedURLEntry: Bool = false,
    hasInlineImageRef: Bool = false,
    hasPreviewImageRef: Bool = false,
    hasPreviewIconRef: Bool = false,
    imageIsGIF: Bool = false,
    formattedText: AttributedString? = nil,
    autoPlayGIFs: Bool = true,
    previewsEnabled: Bool = false,
    currentUserName: String = "Me",
    baseColor: BaseColorSlot = .incoming,
    formattedPath: String? = nil,
    showIncomingHopCount: Bool = false,
    showIncomingRegion: Bool = false,
    configurationShowSenderName: Bool = false,
    senderResolution: NodeNameResolution = NodeNameResolution(displayName: "Sender", matchKind: .exact),
    showTimestamp: Bool = false,
    showDirectionGap: Bool = false,
    showSenderName: Bool = false,
    showNewMessagesDivider: Bool = false,
    translation: MessageTranslationChrome? = nil
  ) -> MessageBuildInputs {
    MessageBuildInputs(
      messageID: messageID,
      previewState: previewState,
      loadedPreview: loadedPreview,
      cachedURL: cachedURL,
      isInlineImageURL: isInlineImageURL,
      hasInlineImageRef: hasInlineImageRef,
      hasPreviewImageRef: hasPreviewImageRef,
      hasPreviewIconRef: hasPreviewIconRef,
      imageIsGIF: imageIsGIF,
      formattedText: formattedText,
      baseColor: baseColor,
      formattedPath: formattedPath,
      senderResolution: senderResolution,
      showTimestamp: showTimestamp,
      showDirectionGap: showDirectionGap,
      showSenderName: showSenderName,
      showNewMessagesDivider: showNewMessagesDivider,
      translation: translation
    )
  }

  private enum FragmentKind: Equatable {
    case text, inlineImage, mcoImage, meshSeq, linkPreview, mapPreview, malwareWarning, reactionSummary
  }

  private static func kind(of fragment: MessageFragment) -> FragmentKind {
    switch fragment {
    case .text: .text
    case .inlineImage: .inlineImage
    case .mcoImage: .mcoImage
    case .meshSeq: .meshSeq
    case .linkPreview: .linkPreview
    case .mapPreview: .mapPreview
    case .malwareWarning: .malwareWarning
    case .reactionSummary: .reactionSummary
    }
  }
}
