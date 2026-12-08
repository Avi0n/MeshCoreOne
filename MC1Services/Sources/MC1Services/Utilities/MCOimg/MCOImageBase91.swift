import Foundation

public enum MCOImageBase91 {
  static func isEncodedText(_ text: Substring) -> Bool {
    Base91.isEncodedText(text)
  }

  public static func encode(_ data: Data) -> String {
    Base91.encode(data)
  }

  public static func decode(_ text: String) throws -> Data {
    try decode(text[...])
  }

  static func decode(_ text: Substring) throws -> Data {
    do {
      return try Base91.decode(text)
    } catch {
      throw MCOImageCodecError.damaged
    }
  }
}
