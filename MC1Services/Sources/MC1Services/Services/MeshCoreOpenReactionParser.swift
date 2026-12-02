import Foundation

struct ParsedMCOReaction: Equatable {
  let emoji: String
  let dartHash: String
}

/// Parses receive-only meshcore-open reactions (`r:{4-char-hex-hash}:{2-char-hex-emoji-index}`).
/// The hash is the lower 16 bits of Dart's `String.hashCode`.
enum MeshCoreOpenReactionParser {
  // MARK: - Parsing

  static func parse(_ text: String) -> ParsedMCOReaction? {
    guard text.count == 9,
          text.hasPrefix("r:"),
          text[text.index(text.startIndex, offsetBy: 6)] == ":" else {
      return nil
    }

    let hashStart = text.index(text.startIndex, offsetBy: 2)
    let hashEnd = text.index(text.startIndex, offsetBy: 6)
    let indexStart = text.index(text.startIndex, offsetBy: 7)

    let hashStr = String(text[hashStart..<hashEnd])
    let indexStr = String(text[indexStart...])

    guard isLowercaseHex(hashStr), isLowercaseHex(indexStr) else {
      return nil
    }

    guard let emojiIndex = UInt8(indexStr, radix: 16),
          Int(emojiIndex) < emojiTable.count else {
      return nil
    }

    return ParsedMCOReaction(
      emoji: emojiTable[Int(emojiIndex)],
      dartHash: hashStr
    )
  }

  // MARK: - Hash Computation

  /// Reimplements Dart VM's 30-bit `String.hashCode` over UTF-16 code units.
  static func dartStringHash(_ codeUnits: [UInt16]) -> UInt32 {
    var hash: UInt32 = 0

    for unit in codeUnits {
      hash = hash &+ UInt32(unit)
      hash = hash &+ (hash &<< 10)
      hash ^= (hash >> 6)
    }

    hash = hash &+ (hash &<< 3)
    hash ^= (hash >> 11)
    hash = hash &+ (hash &<< 15)

    let kHashBitMask: UInt32 = (1 << 30) - 1
    hash &= kHashBitMask

    if hash == 0 { hash = 1 }
    return hash
  }

  /// Computes the 4-char lowercase hex hash of `"\(timestamp)" + senderName + first 5 UTF-16 code units of text`.
  static func computeReactionHash(
    timestamp: UInt32,
    senderName: String?,
    text: String
  ) -> String {
    var codeUnits: [UInt16] = []

    codeUnits.append(contentsOf: String(timestamp).utf16)

    if let senderName {
      codeUnits.append(contentsOf: senderName.utf16)
    }

    codeUnits.append(contentsOf: text.utf16.prefix(5))

    let hash = dartStringHash(codeUnits) & 0xFFFF
    return String(format: "%04x", hash)
  }

  // MARK: - Emoji Table

  /// Wire-index lookup table matching meshcore-open's emoji order (quick, smileys, gestures, hearts, objects).
  static let emojiTable: [String] = [
    // quickEmojis (0x00–0x05)
    "👍", "❤️", "😂", "🎉", "👏", "🔥",
    // smileys (0x06–0x45)
    "😀", "😃", "😄", "😁", "😅", "😂", "🤣", "😊",
    "😇", "🙂", "🙃", "😉", "😌", "😍", "🥰", "😘",
    "😗", "😙", "😚", "😋", "😛", "😝", "😜", "🤪",
    "🤨", "🧐", "🤓", "😎", "🥸", "🤩", "🥳", "😏",
    "😒", "😞", "😔", "😟", "😕", "🙁", "😣", "😖",
    "😫", "😩", "🥺", "😢", "😭", "😤", "😠", "😡",
    "🤬", "🤯", "😳", "🥵", "🥶", "😱", "😨", "😰",
    "😥", "😓", "🤗", "🤔", "🤭", "🤫", "🤥", "😶",
    // gestures (0x46–0x66)
    "👍", "👎", "👊", "✊", "🤛", "🤜", "🤞", "✌️",
    "🤟", "🤘", "👌", "🤌", "🤏", "👈", "👉", "👆",
    "👇", "☝️", "👋", "🤚", "🖐️", "✋", "🖖", "👏",
    "🙌", "👐", "🤲", "🤝", "🙏", "✍️", "💅", "🤳",
    "💪",
    // hearts (0x67–0x86)
    "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
    "🤎", "💔", "❤️‍🔥", "❤️‍🩹", "💕", "💞", "💓", "💗",
    "💖", "💘", "💝", "💟", "💌", "💢", "💥", "💫",
    "💦", "💨", "🕳️", "💬", "👁️‍🗨️", "🗨️", "🗯️", "💭",
    // objects (0x87–0xB7)
    "🎉", "🎊", "🎈", "🎁", "🎀", "🪅", "🪆", "🏆",
    "🥇", "🥈", "🥉", "⚽", "⚾", "🥎", "🏀", "🏐",
    "🏈", "🏉", "🎾", "🥏", "🎳", "🏏", "🏑", "🏒",
    "🥍", "🏓", "🏸", "🥊", "🥋", "🥅", "⛳", "🔥",
    "⭐", "🌟", "✨", "⚡", "💡", "🔦", "🏮", "🪔",
    "📱", "💻", "⌚", "📷", "📺", "📻", "🎵", "🎶",
    "🚀",
  ]

  // MARK: - Private Helpers

  private static func isLowercaseHex(_ string: String) -> Bool {
    string.allSatisfy { $0.isHexDigit && !$0.isUppercase }
  }
}
