import Foundation

/// Single-pass linear HTML metadata parser for Open Graph, Twitter Card,
/// document `<title>`, and `<link>` icon extraction.
enum LinkPreviewHTMLParser {
  struct Metadata: Equatable, Sendable {
    let title: String?
    let imageURL: URL?
    let iconURL: URL?
  }

  private enum TitlePriority: Int, Comparable {
    case openGraph = 1
    case twitter = 2
    case document = 3

    static func < (lhs: TitlePriority, rhs: TitlePriority) -> Bool {
      lhs.rawValue < rhs.rawValue
    }
  }

  private enum ImagePriority: Int, Comparable {
    case openGraphSecureURL = 1
    case openGraph = 2
    case twitter = 3

    static func < (lhs: ImagePriority, rhs: ImagePriority) -> Bool {
      lhs.rawValue < rhs.rawValue
    }
  }

  private enum IconPriority: Int, Comparable {
    case appleTouch = 1
    case standard = 2

    static func < (lhs: IconPriority, rhs: IconPriority) -> Bool {
      lhs.rawValue < rhs.rawValue
    }
  }

  private static let maxTagByteLength = 8192
  private static let maxTitleScanLength = 4096
  static let maxTitleLength = 512
  private static let maxNumericEntityDigits = 8

  private static let commentPrefix = "!--"
  private static let commentSuffix = "-->"
  private static let titleCloseTag = "</title>"
  private static let httpScheme = "http"
  private static let httpsScheme = "https"
  private static let svgSubstring = "svg"
  private static let svgExtension = "svg"

  private static let metaTagName = "meta"
  private static let linkTagName = "link"
  private static let titleTagName = "title"

  private static let attrProperty = "property"
  private static let attrName = "name"
  private static let attrContent = "content"
  private static let attrRel = "rel"
  private static let attrHref = "href"
  private static let attrType = "type"

  private static let propOGTitle = "og:title"
  private static let propTwitterTitle = "twitter:title"
  private static let propOGImageSecureURL = "og:image:secure_url"
  private static let propOGImage = "og:image"
  private static let propOGImageURL = "og:image:url"
  private static let propTwitterImage = "twitter:image"
  private static let propTwitterImageSrc = "twitter:image:src"

  private static let relAppleTouchIcon = "apple-touch-icon"
  private static let relAppleTouchIconPrecomposed = "apple-touch-icon-precomposed"
  private static let relIcon = "icon"

  /// Named entities excluding `&amp;`, which must decode strictly last so
  /// escaped sequences such as `&amp;lt;` do not double-decode.
  private static let namedEntitiesExcludingAmpersand: [(String, String)] = [
    ("&quot;", "\""),
    ("&apos;", "'"),
    ("&lt;", "<"),
    ("&gt;", ">"),
    ("&nbsp;", " ")
  ]
  private static let ampersandEntity = "&amp;"
  private static let ampersandDecoded = "&"

  static func parse(_ html: String, baseURL: URL) -> Metadata? {
    guard !html.isEmpty else { return nil }

    var bestTitle: (priority: TitlePriority, value: String)?
    var bestImage: (priority: ImagePriority, url: URL)?
    var bestIcon: (priority: IconPriority, url: URL)?

    var cursor = html.startIndex
    while cursor < html.endIndex {
      guard let ltIndex = html[cursor...].firstIndex(of: "<") else { break }
      let afterLT = html.index(after: ltIndex)
      guard afterLT < html.endIndex else { break }

      if html[afterLT...].hasPrefix(commentPrefix) {
        let commentStart = html.index(afterLT, offsetBy: commentPrefix.count)
        guard let commentEnd = html.range(of: commentSuffix, range: commentStart..<html.endIndex) else {
          break
        }
        cursor = commentEnd.upperBound
        continue
      }

      let nameEnd = scanASCIILettersEnd(in: html, from: afterLT)
      guard nameEnd > afterLT else {
        cursor = afterLT
        continue
      }

      let tagName = html[afterLT..<nameEnd].lowercased()
      guard tagName == metaTagName || tagName == linkTagName || tagName == titleTagName else {
        cursor = nameEnd
        continue
      }

      guard let gtIndex = html[nameEnd...].firstIndex(of: ">") else {
        break
      }

      let afterGT = html.index(after: gtIndex)
      let tagByteCount = html.utf8.distance(from: ltIndex, to: afterGT)
      guard tagByteCount <= maxTagByteLength else {
        cursor = afterGT
        continue
      }

      if tagName == metaTagName {
        let attributes = parseAttributes(in: html[nameEnd..<gtIndex])
        handleMetaTag(attributes, baseURL: baseURL, bestTitle: &bestTitle, bestImage: &bestImage)
        cursor = afterGT
      } else if tagName == linkTagName {
        let attributes = parseAttributes(in: html[nameEnd..<gtIndex])
        handleLinkTag(attributes, baseURL: baseURL, bestIcon: &bestIcon)
        cursor = afterGT
      } else {
        let isSelfClosing = isSelfClosingTag(in: html, from: nameEnd, to: gtIndex)
        if !isSelfClosing, bestTitle == nil || TitlePriority.document < bestTitle!.priority {
          let limit = html.index(afterGT, offsetBy: maxTitleScanLength, limitedBy: html.endIndex) ?? html.endIndex
          if let closeRange = html.range(of: titleCloseTag, options: .caseInsensitive, range: afterGT..<limit) {
            if let normalized = normalizeTitle(String(html[afterGT..<closeRange.lowerBound])) {
              updateTitle(&bestTitle, candidate: normalized, priority: .document)
            }
            cursor = closeRange.upperBound
            continue
          }
        }
        cursor = afterGT
      }
    }

    guard bestTitle != nil || bestImage != nil || bestIcon != nil else { return nil }
    return Metadata(title: bestTitle?.value, imageURL: bestImage?.url, iconURL: bestIcon?.url)
  }

  private static func handleMetaTag(
    _ attributes: [String: String],
    baseURL: URL,
    bestTitle: inout (priority: TitlePriority, value: String)?,
    bestImage: inout (priority: ImagePriority, url: URL)?
  ) {
    guard let content = attributes[attrContent],
          let rawKey = attributes[attrProperty] ?? attributes[attrName] else {
      return
    }
    let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    switch key {
    case propOGTitle:
      if let normalized = normalizeTitle(content) {
        updateTitle(&bestTitle, candidate: normalized, priority: .openGraph)
      }
    case propTwitterTitle:
      if let normalized = normalizeTitle(content) {
        updateTitle(&bestTitle, candidate: normalized, priority: .twitter)
      }
    case propOGImageSecureURL:
      if let url = resolveHTTPURL(content, baseURL: baseURL) {
        updateImage(&bestImage, candidate: url, priority: .openGraphSecureURL)
      }
    case propOGImage, propOGImageURL:
      if let url = resolveHTTPURL(content, baseURL: baseURL) {
        updateImage(&bestImage, candidate: url, priority: .openGraph)
      }
    case propTwitterImage, propTwitterImageSrc:
      if let url = resolveHTTPURL(content, baseURL: baseURL) {
        updateImage(&bestImage, candidate: url, priority: .twitter)
      }
    default:
      break
    }
  }

  private static func handleLinkTag(
    _ attributes: [String: String],
    baseURL: URL,
    bestIcon: inout (priority: IconPriority, url: URL)?
  ) {
    guard let rel = attributes[attrRel], let href = attributes[attrHref] else { return }
    if let mimeType = attributes[attrType], mimeType.lowercased().contains(svgSubstring) {
      return
    }

    let tokens = Set(rel.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
    let priority: IconPriority
    if tokens.contains(relAppleTouchIcon) || tokens.contains(relAppleTouchIconPrecomposed) {
      priority = .appleTouch
    } else if tokens.contains(relIcon) {
      priority = .standard
    } else {
      return
    }

    guard let url = resolveHTTPURL(href, baseURL: baseURL),
          url.pathExtension.lowercased() != svgExtension else {
      return
    }
    updateIcon(&bestIcon, candidate: url, priority: priority)
  }

  private static func updateTitle(
    _ best: inout (priority: TitlePriority, value: String)?,
    candidate: String,
    priority: TitlePriority
  ) {
    if let current = best, priority >= current.priority { return }
    best = (priority, candidate)
  }

  private static func updateImage(
    _ best: inout (priority: ImagePriority, url: URL)?,
    candidate: URL,
    priority: ImagePriority
  ) {
    if let current = best, priority >= current.priority { return }
    best = (priority, candidate)
  }

  private static func updateIcon(
    _ best: inout (priority: IconPriority, url: URL)?,
    candidate: URL,
    priority: IconPriority
  ) {
    if let current = best, priority >= current.priority { return }
    best = (priority, candidate)
  }

  private static func scanASCIILettersEnd(in string: String, from start: String.Index) -> String.Index {
    var index = start
    while index < string.endIndex, isASCIILetter(string[index]) {
      index = string.index(after: index)
    }
    return index
  }

  private static func isSelfClosingTag(in html: String, from start: String.Index, to end: String.Index) -> Bool {
    var index = end
    while index > start {
      index = html.index(before: index)
      let ch = html[index]
      if ch.isWhitespace { continue }
      return ch == "/"
    }
    return false
  }

  private static func parseAttributes(in tagBody: Substring) -> [String: String] {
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

  private static func resolveHTTPURL(_ rawValue: String, baseURL: URL) -> URL? {
    let trimmed = unescapeHTMLEntities(rawValue).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
          let scheme = resolved.scheme?.lowercased(),
          scheme == httpScheme || scheme == httpsScheme else {
      return nil
    }
    return resolved
  }

  private static func normalizeTitle(_ rawTitle: String) -> String? {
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

  private static func isASCIILetter(_ ch: Character) -> Bool {
    guard let ascii = ch.asciiValue else { return false }
    return (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A)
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
