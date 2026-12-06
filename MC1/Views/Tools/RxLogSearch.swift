import Foundation
import MC1Services

struct RxLogSearch: Sendable, Equatable {
  static let maxIndexedPrefixLength = 3

  private struct HexPrefix: Sendable, Equatable {
    private static let highNibbleShift = 4
    private static let hexLetterOffset: UInt8 = 10
    private static let digitZero = UInt8(ascii: "0")
    private static let digitNine = UInt8(ascii: "9")
    private static let upperA = UInt8(ascii: "A")
    private static let upperF = UInt8(ascii: "F")
    private static let lowerA = UInt8(ascii: "a")
    private static let lowerF = UInt8(ascii: "f")

    let fullBytes: Data
    let trailingNibble: UInt8?

    init?(query: String) {
      guard !query.isEmpty else { return nil }
      var bytes = Data()
      var highNibble: UInt8?
      for byte in query.utf8 {
        guard let nibble = Self.nibble(for: byte) else { return nil }
        if let high = highNibble {
          bytes.append((high << Self.highNibbleShift) | nibble)
          highNibble = nil
        } else {
          highNibble = nibble
        }
      }
      fullBytes = bytes
      trailingNibble = highNibble
    }

    func matches(_ data: Data) -> Bool {
      let requiredCount = fullBytes.count + (trailingNibble == nil ? 0 : 1)
      guard data.count >= requiredCount else { return false }
      if !fullBytes.isEmpty, !data.starts(with: fullBytes) {
        return false
      }
      if let trailingNibble {
        return (data[data.startIndex + fullBytes.count] >> Self.highNibbleShift) == trailingNibble
      }
      return true
    }

    private static func nibble(for byte: UInt8) -> UInt8? {
      switch byte {
      case digitZero...digitNine:
        byte - digitZero
      case upperA...upperF:
        byte - upperA + hexLetterOffset
      case lowerA...lowerF:
        byte - lowerA + hexLetterOffset
      default:
        nil
      }
    }
  }

  let query: String
  private let hexPrefix: HexPrefix?
  private let matchingNodePrefixes: Set<Data>

  init(text: String = "", nodeNames: [Data: String] = [:]) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    query = trimmed
    guard !trimmed.isEmpty else {
      hexPrefix = nil
      matchingNodePrefixes = []
      return
    }
    hexPrefix = HexPrefix(query: trimmed)
    matchingNodePrefixes = Set(
      nodeNames.filter { $0.value.localizedStandardContains(trimmed) }.keys
    )
  }

  var isEmpty: Bool {
    query.isEmpty
  }

  func matches(_ entry: RxLogEntryDTO) -> Bool {
    guard !query.isEmpty else { return true }

    if entry.packetHash.range(of: query, options: [.caseInsensitive, .anchored]) != nil {
      return true
    }
    let textFields = [entry.decodedText, entry.channelName, entry.fromContactName, entry.payloadType.displayName]
    if textFields.contains(where: { $0?.localizedStandardContains(query) == true }) {
      return true
    }

    guard hexPrefix != nil || !matchingNodePrefixes.isEmpty else { return false }
    if RxLogPathFraming(entry: entry).hopHashes(for: entry).contains(where: matchesNode) {
      return true
    }
    if let sender = entry.senderPrefix, matchesNode(sender) {
      return true
    }
    if let recipient = entry.recipientPrefix, matchesNode(recipient) {
      return true
    }
    if let advertKey = entry.advertPublicKey, matchesNode(advertKey) {
      return true
    }
    return false
  }

  private func matchesNode(_ hash: Data) -> Bool {
    if let hexPrefix, hexPrefix.matches(hash) {
      return true
    }
    guard !matchingNodePrefixes.isEmpty else { return false }
    let lookupKey = hash.count <= Self.maxIndexedPrefixLength
      ? hash
      : Data(hash.prefix(Self.maxIndexedPrefixLength))
    return matchingNodePrefixes.contains(lookupKey)
  }
}
