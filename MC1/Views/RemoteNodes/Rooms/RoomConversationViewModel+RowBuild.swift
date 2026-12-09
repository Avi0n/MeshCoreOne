import Foundation
import MC1Services

extension RoomConversationViewModel {
  /// Time gap (in seconds) that breaks message grouping for timestamps.
  static let messageGroupingGapSeconds = 300

  func applyFormattingStyle(_ style: MessageFormattingStyle) {
    guard formattingStyle != style else { return }
    formattingStyle = style
    formattedProseCache.removeAll()
    refreshTiledRows()
  }

  func cachedParsedMeshSeqByID() -> [UUID: ParsedMeshSeqMessage] {
    var result: [UUID: ParsedMeshSeqMessage] = [:]
    let liveIDs = Set(messages.map(\.id))
    if meshSeqCache.count > liveIDs.count {
      meshSeqCache = meshSeqCache.filter { liveIDs.contains($0.key) }
    }
    if formattedProseCache.count > liveIDs.count {
      formattedProseCache = formattedProseCache.filter { liveIDs.contains($0.key) }
    }
    for message in messages {
      if let cached = meshSeqCache[message.id], cached.text == message.text {
        if let parsed = cached.parsed {
          result[message.id] = parsed
        }
      } else if message.text.contains(MeshSeqCodec.textPrefix) {
        let parsed = MeshSeqCodec.parsedSequenceMessage(from: message.text)
        meshSeqCache[message.id] = (text: message.text, parsed: parsed)
        if let parsed {
          result[message.id] = parsed
        }
      } else {
        meshSeqCache[message.id] = (text: message.text, parsed: nil)
      }
    }
    return result
  }

  func cachedFormattedProse(
    for message: RoomMessageDTO,
    proseText: String,
    isPureSequence: Bool
  ) -> AttributedString? {
    guard !isPureSequence, !proseText.isEmpty, let style = formattingStyle else { return nil }
    if let cached = formattedProseCache[message.id],
       cached.prose == proseText,
       cached.isFromSelf == message.isFromSelf {
      return cached.attributed
    }
    let attributed = MessageText.buildFormattedText(
      text: proseText,
      isOutgoing: message.isFromSelf,
      currentUserName: style.currentUserName,
      isHighContrast: style.isHighContrast,
      outgoingTextColor: style.outgoingTextColor,
      hashtagColor: style.hashtagColor,
      identityGamut: style.identityGamut,
      identityBackgroundLuminances: style.identityBackgroundLuminances,
      stripMeshSeqTokens: false
    ).text
    formattedProseCache[message.id] = (
      prose: proseText,
      isFromSelf: message.isFromSelf,
      attributed: attributed
    )
    return attributed
  }

  // MARK: - Timestamp Helpers

  /// Determines if a timestamp should be shown for a message at the given index.
  /// Shows timestamp for first message or when there's a gap > 5 minutes.
  static func shouldShowTimestamp(at index: Int, in messages: [RoomMessageDTO]) -> Bool {
    guard index > 0 else { return true }

    let currentMessage = messages[index]
    let previousMessage = messages[index - 1]

    let gap = abs(Int(currentMessage.timestamp) - Int(previousMessage.timestamp))
    return gap > messageGroupingGapSeconds
  }

  /// Incoming rooms cluster on `authorKeyPrefix` plus `messageGroupingGapSeconds`.
  /// Display-name matches do not merge prefixes.
  static func incomingClusterContinues(from earlier: RoomMessageDTO, to later: RoomMessageDTO) -> Bool {
    guard !earlier.isFromSelf, !later.isFromSelf else { return false }
    let gap = abs(Int(later.timestamp) - Int(earlier.timestamp))
    guard gap <= messageGroupingGapSeconds else { return false }
    return earlier.authorKeyPrefix == later.authorKeyPrefix
  }

  /// Name on cluster-start, avatar on cluster-end.
  static func incomingBookends(in messages: [RoomMessageDTO]) -> (nameIDs: Set<UUID>, avatarIDs: Set<UUID>) {
    var nameIDs: Set<UUID> = []
    var avatarIDs: Set<UUID> = []
    for (index, message) in messages.enumerated() {
      guard !message.isFromSelf else { continue }
      let previous = index > 0 ? messages[index - 1] : nil
      let next = index + 1 < messages.count ? messages[index + 1] : nil
      let continuesFromPrevious = previous.map { incomingClusterContinues(from: $0, to: message) } ?? false
      let continuesToNext = next.map { incomingClusterContinues(from: message, to: $0) } ?? false
      if !continuesFromPrevious { nameIDs.insert(message.id) }
      if !continuesToNext { avatarIDs.insert(message.id) }
    }
    return (nameIDs, avatarIDs)
  }

  func buildTiledRows(
    parseByID: [UUID: ParsedMeshSeqMessage],
    translations: [UUID: MessageTranslationChrome] = [:]
  ) -> [RoomTiledRow] {
    Self.tiledRows(
      in: messages,
      translations: translations,
      parseByID: parseByID,
      formattedProse: { message, proseText, isPureSequence in
        self.cachedFormattedProse(
          for: message,
          proseText: proseText,
          isPureSequence: isPureSequence
        )
      }
    )
  }

  static func tiledRows(
    in messages: [RoomMessageDTO],
    translations: [UUID: MessageTranslationChrome] = [:],
    parseByID: [UUID: ParsedMeshSeqMessage]? = nil,
    formattedProse: ((RoomMessageDTO, String, Bool) -> AttributedString?)? = nil
  ) -> [RoomTiledRow] {
    let bookends = incomingBookends(in: messages)
    return messages.enumerated().map { index, message in
      let parsed = parseByID != nil
        ? parseByID?[message.id]
        : MeshSeqCodec.parsedSequenceMessage(from: message.text)
      let proseText = parsed?.proseText
      let effectiveProse = proseText ?? message.text
      let formatted = formattedProse?(
        message,
        effectiveProse,
        parsed?.isPureSequenceMessage ?? false
      )
      return RoomTiledRow(
        message: message,
        showTimestamp: shouldShowTimestamp(at: index, in: messages),
        showSenderName: bookends.nameIDs.contains(message.id),
        showAvatar: bookends.avatarIDs.contains(message.id),
        translation: translations[message.id],
        meshSeqs: parsed?.contents ?? [],
        proseText: proseText,
        formattedProse: formatted
      )
    }
  }
}
