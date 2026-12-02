import Foundation

extension LinkPreviewHTMLParser {
  static func parseAttributes(in tagBody: Substring) -> [String: String] {
    var attributes: [String: String] = [:]
    var index = tagBody.startIndex

    while index < tagBody.endIndex {
      while index < tagBody.endIndex, tagBody[index].isWhitespace || tagBody[index] == "/" {
        index = tagBody.index(after: index)
      }
      guard index < tagBody.endIndex else { break }

      let nameStart = index
      while index < tagBody.endIndex, isAttributeNameChar(tagBody[index]) {
        index = tagBody.index(after: index)
      }
      guard index > nameStart else {
        index = tagBody.index(after: index)
        continue
      }
      let name = tagBody[nameStart..<index].lowercased()

      while index < tagBody.endIndex, tagBody[index].isWhitespace {
        index = tagBody.index(after: index)
      }
      guard index < tagBody.endIndex, tagBody[index] == "=" else { continue }
      index = tagBody.index(after: index)

      while index < tagBody.endIndex, tagBody[index].isWhitespace {
        index = tagBody.index(after: index)
      }
      guard index < tagBody.endIndex else { break }

      let value: String
      let quote = tagBody[index]
      if quote == "\"" || quote == "'" {
        let valueStart = tagBody.index(after: index)
        if let closeQuote = tagBody[valueStart...].firstIndex(of: quote) {
          value = String(tagBody[valueStart..<closeQuote])
          index = tagBody.index(after: closeQuote)
        } else {
          value = String(tagBody[valueStart...])
          index = tagBody.endIndex
        }
      } else {
        let valueStart = index
        while index < tagBody.endIndex, !tagBody[index].isWhitespace {
          index = tagBody.index(after: index)
        }
        value = String(tagBody[valueStart..<index])
      }

      if attributes[name] == nil {
        attributes[name] = value
      }
    }

    return attributes
  }

  static func resolveHTTPURL(_ rawValue: String, baseURL: URL) -> URL? {
    let trimmed = unescapeHTMLEntities(rawValue).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
          let scheme = resolved.scheme?.lowercased(),
          scheme == httpScheme || scheme == httpsScheme else {
      return nil
    }
    return resolved
  }

  static func normalizeTitle(_ rawTitle: String) -> String? {
    let decoded = unescapeHTMLEntities(rawTitle)
    let collapsed = decoded
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    guard !collapsed.isEmpty else { return nil }
    if collapsed.count <= maxTitleLength {
      return collapsed
    }
    return String(collapsed.prefix(maxTitleLength))
  }

  static func isASCIILetter(_ ch: Character) -> Bool {
    guard let ascii = ch.asciiValue else { return false }
    return (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A)
  }

  private static func unescapeHTMLEntities(_ string: String) -> String {
    guard string.contains("&") else { return string }
    var result = namedEntitiesExcludingAmpersand.reduce(string) { current, entity in
      current.replacingOccurrences(of: entity.0, with: entity.1)
    }
    if result.contains("&#") {
      result = decodeNumericEntities(in: result)
    }
    return result.replacingOccurrences(of: ampersandEntity, with: ampersandDecoded)
  }

  private static func decodeNumericEntities(in string: String) -> String {
    var output = ""
    output.reserveCapacity(string.utf8.count)
    var index = string.startIndex

    while index < string.endIndex {
      guard let ampRange = string.range(of: "&#", range: index..<string.endIndex) else {
        output.append(contentsOf: string[index...])
        break
      }
      output.append(contentsOf: string[index..<ampRange.lowerBound])

      let bodyStart = ampRange.upperBound
      let scanEnd = string.index(bodyStart, offsetBy: maxNumericEntityDigits + 2, limitedBy: string.endIndex)
        ?? string.endIndex
      if let semiIndex = string[bodyStart..<scanEnd].firstIndex(of: ";"),
         let scalar = parseNumericScalar(string[bodyStart..<semiIndex]) {
        output.unicodeScalars.append(scalar)
        index = string.index(after: semiIndex)
      } else {
        output.append(contentsOf: string[ampRange])
        index = ampRange.upperBound
      }
    }

    return output
  }

  private static func parseNumericScalar(_ digits: Substring) -> UnicodeScalar? {
    guard !digits.isEmpty else { return nil }
    let codePoint: UInt32?
    if digits.first == "x" || digits.first == "X" {
      let hex = digits.dropFirst()
      codePoint = (!hex.isEmpty && hex.count <= maxNumericEntityDigits) ? UInt32(hex, radix: 16) : nil
    } else {
      codePoint = digits.count <= maxNumericEntityDigits ? UInt32(digits, radix: 10) : nil
    }
    guard let codePoint, codePoint != 0, let scalar = UnicodeScalar(codePoint) else {
      return nil
    }
    return scalar
  }

  private static func isAttributeNameChar(_ ch: Character) -> Bool {
    guard let ascii = ch.asciiValue else { return false }
    return (ascii >= 0x41 && ascii <= 0x5A)
      || (ascii >= 0x61 && ascii <= 0x7A)
      || (ascii >= 0x30 && ascii <= 0x39)
      || ascii == 0x2D // -
      || ascii == 0x5F // _
      || ascii == 0x3A // :
  }
}
