import Foundation

public enum MeshSeqTextCleaner: Sendable {
  public static let messageMaxCodePoints = 40

  private static let quoteScalars: Set<UInt32> = [
    0x201C, 0x201D, 0x201E, 0x201F, 0x2033, 0x02BA
  ]
  private static let ellipsisScalar: UInt32 = 0x2026
  private static let droppedTextScalars: Set<UInt32> = {
    var set: Set<UInt32> = [
      0x0085, 0x00A0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x2060, 0x3000, 0xFEFF
    ]
    for scalar in 0x0009...0x000D {
      set.insert(UInt32(scalar))
    }
    for scalar in 0x001C...0x0020 {
      set.insert(UInt32(scalar))
    }
    for scalar in 0x2000...0x200D {
      set.insert(UInt32(scalar))
    }
    return set
  }()

  private static let messageSpaceScalars: Set<UInt32> = [
    0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x2028, 0x2029
  ]
  private static let messageDroppedScalars: Set<UInt32> = {
    var set: Set<UInt32> = [0x061C, 0x200E, 0x200F]
    for scalar in 0x0000...0x001F {
      set.insert(UInt32(scalar))
    }
    for scalar in 0x007F...0x009F {
      set.insert(UInt32(scalar))
    }
    for scalar in 0x202A...0x202E {
      set.insert(UInt32(scalar))
    }
    for scalar in 0x2066...0x2069 {
      set.insert(UInt32(scalar))
    }
    return set
  }()

  public static func cleanText(_ text: String) -> String {
    var output = String.UnicodeScalarView()
    output.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      let value = scalar.value
      if quoteScalars.contains(value) {
        output.append("\"")
      } else if value == ellipsisScalar {
        output.append(".")
        output.append(".")
        output.append(".")
      } else if droppedTextScalars.contains(value) {
        continue
      } else {
        output.append(scalar)
      }
    }
    return String(output)
  }

  public static func cleanMessage(_ bytes: Data) -> String? {
    let decoded = String(decoding: bytes, as: UTF8.self)
    var scalars: [UnicodeScalar] = []
    scalars.reserveCapacity(min(decoded.unicodeScalars.count, messageMaxCodePoints))
    var pendingSpace = false

    for scalar in decoded.unicodeScalars {
      let value = scalar.value
      if messageSpaceScalars.contains(value) || scalar == " " {
        if !scalars.isEmpty {
          pendingSpace = true
        }
        continue
      }
      if messageDroppedScalars.contains(value) {
        continue
      }
      if pendingSpace {
        if scalars.count < messageMaxCodePoints {
          scalars.append(" ")
        }
        pendingSpace = false
      }
      if scalars.count >= messageMaxCodePoints {
        break
      }
      scalars.append(scalar)
    }

    while scalars.last == " " {
      scalars.removeLast()
    }
    guard !scalars.isEmpty else { return nil }
    return String(String.UnicodeScalarView(scalars))
  }
}
