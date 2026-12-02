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

  private enum TagEndResult {
    case found(String.Index)
    case exceededLimit(resumeAt: String.Index)
    case unterminated
  }

  private static let maxTagByteLength = 8192
  private static let maxTitleScanByteLength = 4096
  static let maxTitleLength = 512
  static let maxNumericEntityDigits = 8

  private static let commentPrefix = "!--"
  private static let commentSuffix = "-->"
  private static let titleCloseTag = "</title>"
  static let httpScheme = "http"
  static let httpsScheme = "https"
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
  static let namedEntitiesExcludingAmpersand: [(String, String)] = [
    ("&quot;", "\""),
    ("&apos;", "'"),
    ("&lt;", "<"),
    ("&gt;", ">"),
    ("&nbsp;", " ")
  ]
  static let ampersandEntity = "&amp;"
  static let ampersandDecoded = "&"

  static func parse(_ html: String, baseURL: URL) -> Metadata? {
    guard !html.isEmpty else { return nil }

    var bestTitle: (priority: TitlePriority, value: String)?
    var bestImage: (priority: ImagePriority, url: URL)?
    var bestIcon: (priority: IconPriority, url: URL)?
    var cachedTitleClose: Range<String.Index>?
    var titleCloseExhausted = false

    var cursor = html.startIndex
    tagLoop: while cursor < html.endIndex {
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
      guard nameEnd < html.endIndex else { break }
      let boundary = html[nameEnd]
      guard boundary.isWhitespace || boundary == "/" || boundary == ">" else {
        cursor = nameEnd
        continue
      }

      let tagName = html[afterLT..<nameEnd].lowercased()
      guard tagName == metaTagName || tagName == linkTagName || tagName == titleTagName else {
        cursor = nameEnd
        continue
      }

      let gtIndex: String.Index
      switch findTagEnd(in: html, from: nameEnd, tagStart: ltIndex) {
      case let .found(index):
        gtIndex = index
      case let .exceededLimit(resumeAt):
        cursor = resumeAt
        continue
      case .unterminated:
        break tagLoop
      }

      let afterGT = html.index(after: gtIndex)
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
          if !titleCloseExhausted, cachedTitleClose == nil || cachedTitleClose!.lowerBound < afterGT {
            cachedTitleClose = html.range(of: titleCloseTag, options: .caseInsensitive, range: afterGT..<html.endIndex)
            if cachedTitleClose == nil {
              titleCloseExhausted = true
            }
          }
          if let closeRange = cachedTitleClose,
             html.utf8.distance(from: afterGT, to: closeRange.lowerBound) <= maxTitleScanByteLength {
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

  private static func findTagEnd(
    in html: String,
    from start: String.Index,
    tagStart: String.Index
  ) -> TagEndResult {
    let byteLimit = html.utf8.index(tagStart, offsetBy: maxTagByteLength, limitedBy: html.endIndex) ?? html.endIndex
    var index = start
    var quote: Character?

    while index < byteLimit {
      let ch = html[index]
      if let activeQuote = quote {
        if ch == activeQuote {
          quote = nil
        }
      } else if ch == "\"" || ch == "'" {
        quote = ch
      } else if ch == ">" {
        return .found(index)
      }
      index = html.index(after: index)
    }

    return index < html.endIndex ? .exceededLimit(resumeAt: index) : .unterminated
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
}
