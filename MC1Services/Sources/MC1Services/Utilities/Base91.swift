import Foundation

public enum Base91Error: Error, Equatable, Sendable {
  case invalidCharacter
}

public enum Base91: Sendable {
  private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&()*+,./:;<=>?@[]^_`{|}~\"".utf8)
  private static let decodeTable = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
  private static let radix = 91
  private static let shortMask = 8191
  private static let longMask = 16383
  private static let shortThreshold = 88
  private static let byteMask = 255
  private static let minQueuedOutputBits = 8
  private static let minPairTriggerBits = 14
  private static let singleByteRemainderBits = 7

  public static func isEncodedText(_ text: Substring) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { decodeTable[$0] != nil }
  }

  public static func encode(_ data: Data) -> String {
    var output: [UInt8] = []
    output.reserveCapacity(data.count * 2)
    var queue = 0
    var bits = 0
    for byte in data {
      queue |= Int(byte) << bits
      bits += minQueuedOutputBits
      if bits >= minPairTriggerBits {
        var value = queue & shortMask
        let consumed = value > shortThreshold ? 13 : 14
        if consumed == 14 { value = queue & longMask }
        queue >>= consumed
        bits -= consumed
        output.append(alphabet[value % radix])
        output.append(alphabet[value / radix])
      }
    }
    if bits > 0 {
      output.append(alphabet[queue % radix])
      if bits > singleByteRemainderBits || queue > radix - 1 {
        output.append(alphabet[queue / radix])
      }
    }
    return String(decoding: output, as: UTF8.self)
  }

  public static func decode(_ text: String) throws -> Data {
    try decode(text[...])
  }

  public static func decode(_ text: Substring) throws -> Data {
    var output = Data()
    output.reserveCapacity(text.utf8.count)
    var value = -1
    var queue = 0
    var bits = 0
    for character in text.utf8 {
      guard let decoded = decodeTable[character] else {
        throw Base91Error.invalidCharacter
      }
      if value < 0 {
        value = decoded
      } else {
        value += decoded * radix
        queue |= value << bits
        bits += (value & shortMask) > shortThreshold ? 13 : 14
        while bits >= minQueuedOutputBits {
          output.append(UInt8(queue & byteMask))
          queue >>= minQueuedOutputBits
          bits -= minQueuedOutputBits
        }
        value = -1
      }
    }
    if value >= 0 {
      output.append(UInt8((queue | (value << bits)) & byteMask))
    }
    return output
  }
}
