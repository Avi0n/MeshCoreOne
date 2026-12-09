import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("RoomConversationViewModel translation")
@MainActor
struct RoomConversationViewModelTranslationTests {
  private let german = "Guten Morgen, wie geht es dir heute?"
  private let sessionID = UUID()
  private let showingEnglish = MessageTranslationChrome.Phase.showing(
    translatedText: "Hello",
    targetLanguageCode: "en"
  )

  @Test
  func `translation-only change makes RoomTiledRow unequal`() {
    let message = roomMessage(text: german)
    let without = RoomTiledRow(
      message: message,
      showTimestamp: true,
      showSenderName: true,
      showAvatar: true,
      translation: nil
    )
    let withOffer = RoomTiledRow(
      message: message,
      showTimestamp: true,
      showSenderName: true,
      showAvatar: true,
      translation: MessageTranslationChrome(phase: .offer, sourceLanguageCode: "de")
    )
    #expect(without != withOffer)
  }

  @Test
  func `from-self foreign-language message has no translation chrome`() throws {
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    let message = roomMessage(text: german, isFromSelf: true)
    viewModel.appendMessageIfNew(message)

    let row = try #require(viewModel.tiledRows.first)
    #expect(row.translation == nil)
    #expect(viewModel.detectedLanguages[message.id] == nil)
  }

  @Test
  func `incoming reading keeps nil translation and the wire displayedText`() throws {
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    let text = "MECP/0/M01 \(german)"
    let message = roomMessage(text: text)
    viewModel.detectedLanguages[message.id] = .identified(languageCode: "de")
    viewModel.appendMessageIfNew(message)

    let row = try #require(viewModel.tiledRows.first)
    #expect(viewModel.detectedLanguages[message.id] == .identified(languageCode: "de"))
    #expect(row.translation == nil)
    #expect(viewModel.displayedText(for: row.message) == text)
  }

  @Test
  func `detector maps land chrome on the materialized row`() throws {
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    viewModel.appendMessageIfNew(roomMessage(text: german))

    let row = try #require(viewModel.tiledRows.first)
    #expect(row.translation?.phase == .offer)
    #expect(row.translation?.sourceLanguageCode == "de")
  }

  @Test
  func `disabled offers skip detection and chrome until re-enabled`() throws {
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    viewModel.applyTranslationOffersEnabled(false)
    let message = roomMessage(text: german)
    viewModel.appendMessageIfNew(message)

    #expect(try #require(viewModel.tiledRows.first).translation == nil)
    #expect(viewModel.detectedLanguages[message.id] == nil)

    viewModel.applyTranslationOffersEnabled(true)
    #expect(try #require(viewModel.tiledRows.first).translation?.phase == .offer)
  }

  @Test
  func `toggle and fake translator show then restore without writing stored text`() async throws {
    let viewModel = seededGermanRoom()
    let message = try #require(viewModel.messages.first)
    let translator = CountingMessageTranslator()

    viewModel.performTranslationAction(for: message.id)
    #expect(viewModel.tiledRows.first?.translation?.phase == .inProgress)
    try await performCurrent(viewModel, using: translator)

    #expect(viewModel.tiledRows.first?.translation?.phase == showingEnglish)
    #expect(viewModel.displayedText(for: message) == "Hello")
    #expect(viewModel.messages.first?.text == german)
    #expect(viewModel.errorMessage == nil)

    viewModel.performTranslationAction(for: message.id)
    #expect(viewModel.tiledRows.first?.translation?.phase == .offer)
    #expect(viewModel.messages.first?.text == german)

    viewModel.performTranslationAction(for: message.id)
    #expect(viewModel.tiledRows.first?.translation?.phase == showingEnglish)
    #expect(translator.translateCount == 1)
  }

  @Test
  func `mixed-prose sq1: message strips sequence before translation while pure sequence suppresses translation`() async throws {
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    let pure = roomMessage(text: ringtone, timestamp: 99)
    let mixed = roomMessage(text: "\(german) \(ringtone)", timestamp: 100)
    viewModel.appendMessageIfNew(pure)
    viewModel.appendMessageIfNew(mixed)

    let pureRow = try #require(viewModel.tiledRows.first { $0.id == pure.id })
    #expect(pureRow.translation == nil)
    #expect(pureRow.meshSeqs.count == 1)
    #expect(pureRow.proseText == "")

    let mixedRow = try #require(viewModel.tiledRows.first { $0.id == mixed.id })
    #expect(mixedRow.translation?.phase == .offer)
    #expect(mixedRow.meshSeqs.count == 1)
    #expect(mixedRow.proseText == german)

    let recorder = RecordingMessageTranslator()
    viewModel.performTranslationAction(for: mixed.id)
    try await performCurrent(viewModel, using: recorder)
    #expect(recorder.lastInput == german)
    #expect(recorder.lastInput?.contains("sq1:") == false)
  }

  @Test
  func `needs download leaves the in-flight request for the system sheet`() async throws {
    let viewModel = seededGermanRoom()
    let message = try #require(viewModel.messages.first)
    let translator = CountingMessageTranslator()
    translator.result = .failure(MessageTranslationNeedsDownloadError())

    viewModel.performTranslationAction(for: message.id)
    let result = try await performCurrent(viewModel, using: translator)

    #expect(result == .needsDownload)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.translationSessionRequest?.messageID == message.id)
    #expect(viewModel.tiledRows.first?.translation?.phase == .inProgress)
  }

  @Test
  func `translator throw presents system overlay and returns to offer`() async throws {
    let viewModel = seededGermanRoom()
    let message = try #require(viewModel.messages.first)
    let translator = CountingMessageTranslator()
    translator.result = .failure(RoomTranslationTestError.failed)

    viewModel.performTranslationAction(for: message.id)
    let result = try await performCurrent(viewModel, using: translator)

    #expect(result == .presentSystemOverlay(text: german))
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.tiledRows.first?.translation?.phase == .offer)
    #expect(viewModel.translationSessionRequest == nil)
    #expect(viewModel.messages.first?.text == german)
  }

  @Test
  func `cancellation leaves offer without errorMessage`() async throws {
    let viewModel = seededGermanRoom()
    let message = try #require(viewModel.messages.first)
    let translator = CountingMessageTranslator()
    translator.result = .failure(CancellationError())

    viewModel.performTranslationAction(for: message.id)
    let result = try await performCurrent(viewModel, using: translator)

    #expect(result == .finished)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.tiledRows.first?.translation?.phase == .offer)
  }

  @Test
  func `download UI cancel leaves offer without errorMessage`() async throws {
    let viewModel = seededGermanRoom()
    let message = try #require(viewModel.messages.first)
    let translator = CountingMessageTranslator()
    translator.result = .failure(CocoaError(.userCancelled))

    viewModel.performTranslationAction(for: message.id)
    let result = try await performCurrent(viewModel, using: translator)

    #expect(result == .finished)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.tiledRows.first?.translation?.phase == .offer)
    #expect(viewModel.translationSessionRequest == nil)
    #expect(viewModel.messages.first?.text == german)
  }

  @Test
  func `applyFormattingStyle caches mixed-prose formatting, skips pure sequences, and prunes removed rows`() throws {
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let viewModel = RoomConversationViewModel()
    let pure = roomMessage(text: ringtone, timestamp: 100)
    let mixed = roomMessage(text: "check \(ringtone)", timestamp: 200)
    viewModel.messages = [pure, mixed]

    let lightStyle = RoomConversationViewModel.FormattingStyle(
      theme: .default,
      colorScheme: .light,
      contrast: .standard
    )
    viewModel.applyFormattingStyle(lightStyle)

    let pureRow = try #require(viewModel.tiledRows.first { $0.id == pure.id })
    #expect(pureRow.formattedProse == nil)

    let mixedRow = try #require(viewModel.tiledRows.first { $0.id == mixed.id })
    let lightProse = try #require(mixedRow.formattedProse)
    #expect(String(lightProse.characters) == "check")

    let darkStyle = RoomConversationViewModel.FormattingStyle(
      theme: .default,
      colorScheme: .dark,
      contrast: .increased
    )
    viewModel.applyFormattingStyle(darkStyle)
    let updatedMixedRow = try #require(viewModel.tiledRows.first { $0.id == mixed.id })
    #expect(updatedMixedRow.formattedProse != nil)

    viewModel.messages = [mixed]
    let parsedAfterShrink = viewModel.cachedParsedMeshSeqByID()
    #expect(parsedAfterShrink[pure.id] == nil)
    #expect(parsedAfterShrink[mixed.id] != nil)
  }

  @discardableResult
  private func performCurrent(
    _ viewModel: RoomConversationViewModel,
    using translator: any MessageTranslating
  ) async throws -> TranslationPerformResult {
    let request = try #require(viewModel.translationSessionRequest)
    return await viewModel.performPendingTranslation(using: translator, for: request)
  }

  private func seededGermanRoom() -> RoomConversationViewModel {
    let viewModel = RoomConversationViewModel()
    viewModel.preferredLanguageCode = "en"
    viewModel.appendMessageIfNew(roomMessage(text: german))
    return viewModel
  }

  private func roomMessage(
    text: String,
    timestamp: UInt32 = 100,
    isFromSelf: Bool = false
  ) -> RoomMessageDTO {
    RoomMessageDTO(
      sessionID: sessionID,
      authorKeyPrefix: Data([0xAA]),
      authorName: "Alice",
      text: text,
      timestamp: timestamp,
      isFromSelf: isFromSelf
    )
  }
}

private enum RoomTranslationTestError: Error {
  case failed
}

@MainActor
private final class CountingMessageTranslator: MessageTranslating {
  var translateCount = 0
  var result: Result<String, Error> = .success("Hello")

  func translate(_: String) async throws -> String {
    translateCount += 1
    return try result.get()
  }
}

@MainActor
private final class RecordingMessageTranslator: MessageTranslating {
  var lastInput: String?

  func translate(_ text: String) async throws -> String {
    lastInput = text
    return "Hello"
  }
}
