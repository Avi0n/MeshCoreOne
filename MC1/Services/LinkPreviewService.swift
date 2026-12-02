import Foundation
import ImageIO
import MC1Services
import os
import UIKit

/// Metadata extracted from a URL for link previews
struct LinkPreviewMetadata {
  let url: URL
  let title: String?
  let imageData: Data?
  let iconData: Data?
}

/// Abstracts the network metadata fetch so the cache layer's fetch
/// coalescing can be tested without real network I/O.
protocol LinkMetadataFetching: Sendable {
  func fetchMetadata(for url: URL) async -> LinkPreviewMetadata?
}

/// Service for extracting URLs from text and fetching link metadata
final class LinkPreviewService: LinkMetadataFetching, Sendable {
  /// Not private: shared with the scrape/image-fetch helpers declared in
  /// this type's extension.
  let logger = Logger(subsystem: "com.mc1", category: "LinkPreviewService")

  /// Preview fetch session. Production shares `sharedScrapeSession`; tests inject
  /// a `URLProtocol`-backed session.
  let scrapeSession: URLSession
  let isSafeURL: @Sendable (URL) async -> Bool

  init(
    scrapeSession: URLSession? = nil,
    isSafeURL: @escaping @Sendable (URL) async -> Bool = { await URLSafetyChecker.isSafe($0) }
  ) {
    self.scrapeSession = scrapeSession ?? Self.sharedScrapeSession
    self.isSafeURL = isSafeURL
  }

  /// Shared URL detector instance to avoid creating NSDataDetector on every call
  private static let urlDetector: NSDataDetector? = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// Extracts a Giphy GIF URL from meshcore-open `g:{id}` message format.
  /// - Parameter text: Message text to check
  /// - Returns: Giphy direct GIF URL if text matches `g:{id}` format, nil otherwise
  static func extractGiphyGIFURL(from text: String) -> URL? {
    guard text.contains("g:") else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = trimmed.wholeMatch(of: /g:([A-Za-z0-9_-]+)/) else { return nil }
    return URL(string: "https://media.giphy.com/media/\(match.1)/giphy.gif")
  }

  /// Extracts the first HTTP/HTTPS URL from text, excluding URLs within mentions.
  /// - Parameter text: Message text to scan
  /// - Returns: First HTTP(S) URL found outside mentions, or nil
  static func extractFirstURL(from text: String) -> URL? {
    extractAllURLs(in: text).first
  }

  /// Extracts every HTTP/HTTPS URL from text, in document order. Used by the
  /// receive-time prefetcher and the per-message URL-detection writer so
  /// both paths see the same set of URLs:
  /// - meshcore-open `g:{id}` short-codes are expanded to direct Giphy URLs
  /// - URLs inside `@[mention]` ranges are skipped
  /// - schemes are restricted to HTTP / HTTPS
  static func extractAllURLs(in text: String) -> [URL] {
    guard !text.isEmpty else { return [] }

    // Check for meshcore-open g:{giphy_id} format first; when present it
    // is the entire message (trimmed wholeMatch), so no detector pass.
    if let gifURL = extractGiphyGIFURL(from: text) {
      return [gifURL]
    }

    guard let detector = urlDetector else { return [] }

    let mentionRanges = extractMentionRanges(from: text)
    let range = NSRange(text.startIndex..., in: text)
    let matches = detector.matches(in: text, options: [], range: range)

    var urls: [URL] = []
    urls.reserveCapacity(matches.count)
    for match in matches {
      guard let url = match.url,
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https" else {
        continue
      }

      let urlRange = match.range
      let overlapsWithMention = mentionRanges.contains { mentionRange in
        NSIntersectionRange(urlRange, mentionRange).length > 0
      }
      if overlapsWithMention { continue }

      urls.append(url)
    }

    return urls
  }

  /// Cached mention regex to avoid re-creating on every call
  private static let mentionRegex: NSRegularExpression? = try? NSRegularExpression(pattern: MentionUtilities.mentionPattern)

  /// Extracts ranges of all mentions in the text (format: @[name])
  private static func extractMentionRanges(from text: String) -> [NSRange] {
    guard text.contains("@["), let regex = mentionRegex else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).map(\.range)
  }

  /// Fetches metadata for a URL over the hardened redirect-validated HTTP
  /// client, handling both HTML pages and direct raster image responses.
  func fetchMetadata(for url: URL) async -> LinkPreviewMetadata? {
    let requestURL = Self.httpsScrapeURL(for: url)
    guard await isSafeURL(requestURL) else {
      logger.warning("Blocked metadata fetch to unsafe URL: \(requestURL.host() ?? "unknown")")
      return nil
    }

    guard let pageResult = await fetchPageOrDirectImage(for: requestURL) else {
      return nil
    }

    switch pageResult {
    case let .directImage(imageData):
      return LinkPreviewMetadata(url: url, title: nil, imageData: imageData, iconData: nil)

    case let .html(parsed):
      async let heroImageResult: Data? = {
        guard let imageURL = parsed.imageURL else { return nil }
        let safeImageURL = Self.httpsScrapeURL(for: imageURL)
        guard await self.isSafeURL(safeImageURL) else { return nil }
        return await self.loadImageData(from: safeImageURL)
      }()

      async let iconResult: Data? = {
        guard let iconURL = parsed.iconURL else { return nil }
        let safeIconURL = Self.httpsScrapeURL(for: iconURL)
        guard await self.isSafeURL(safeIconURL) else { return nil }
        return await self.loadIconData(from: safeIconURL)
      }()

      let imageData = await heroImageResult
      let iconData = await iconResult
      guard parsed.title != nil || imageData != nil || iconData != nil else { return nil }
      return LinkPreviewMetadata(url: url, title: parsed.title, imageData: imageData, iconData: iconData)
    }
  }

  /// Maximum hero image size in bytes (500KB)
  private static let maxImageSize = 500 * 1024
  private static let maxImagePixelDimension = 2000
  static let maxIconSize = 32 * 1024
  static let maxIconPixelDimension = 96
  private static let maxSourcePixelDimension = 16384
  private static let maxSourcePixelCount: Int64 = 64_000_000
  private static let minCompressedPixelDimension = 64
  private static let initialCompressionQualities: [CGFloat] = [0.8, 0.6, 0.4, 0.2, 0.1]
  private static let downscaleCompressionQualities: [CGFloat] = [0.6, 0.2]
  private static let resizeDownscaleMargin = 0.9
  private static let maxResizePasses = 2

  /// Caps image data to the specified byte and pixel bounds, rejecting invalid
  /// bytes and extreme dimensions before ImageIO allocates full raster buffers.
  func fitToMaxSize(
    _ data: Data?,
    maxBytes: Int = LinkPreviewService.maxImageSize,
    maxPixelDimension: Int = LinkPreviewService.maxImagePixelDimension
  ) -> Data? {
    guard let data, let dimensions = ImageHeaderDecoder.decodeDimensions(from: data) else {
      return nil
    }
    let maxDimension = max(dimensions.width, dimensions.height)
    let pixelCount = Int64(dimensions.width) * Int64(dimensions.height)
    guard maxDimension <= Self.maxSourcePixelDimension,
          pixelCount <= Self.maxSourcePixelCount else {
      return nil
    }
    if data.count <= maxBytes, maxDimension <= maxPixelDimension {
      return data
    }
    return compressImage(
      data: data,
      maxSourceDimension: maxDimension,
      maxPixelDimension: maxPixelDimension,
      maxSize: maxBytes
    )
  }

  private func compressImage(
    data: Data,
    maxSourceDimension: Int,
    maxPixelDimension: Int,
    maxSize: Int
  ) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

    var targetMaxPixel = min(maxSourceDimension, maxPixelDimension)
    guard let initialThumb = Self.thumbnailImage(from: source, maxPixelSize: targetMaxPixel) else {
      return nil
    }
    let initialAttempt = Self.encodedJPEG(initialThumb, qualities: Self.initialCompressionQualities, maxSize: maxSize)
    if let compressed = initialAttempt.data {
      logger.debug("Compressed image from \(data.count) to \(compressed.count) bytes")
      return compressed
    }

    var lastByteCount = initialAttempt.lastByteCount
    for _ in 0..<Self.maxResizePasses {
      guard lastByteCount > 0 else { break }
      let scale = sqrt(Double(maxSize) / Double(lastByteCount)) * Self.resizeDownscaleMargin
      let nextMaxPixel = max(Self.minCompressedPixelDimension, Int(floor(Double(targetMaxPixel) * scale)))
      guard nextMaxPixel < targetMaxPixel else { break }
      targetMaxPixel = nextMaxPixel

      guard let resizedThumb = Self.thumbnailImage(from: source, maxPixelSize: targetMaxPixel) else {
        return nil
      }
      let resizedAttempt = Self.encodedJPEG(resizedThumb, qualities: Self.downscaleCompressionQualities, maxSize: maxSize)
      if let compressed = resizedAttempt.data {
        logger.debug("Compressed image from \(data.count) to \(compressed.count) bytes")
        return compressed
      }
      lastByteCount = resizedAttempt.lastByteCount
    }

    return nil
  }

  private static func thumbnailImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func encodedJPEG(
    _ image: CGImage,
    qualities: [CGFloat],
    maxSize: Int
  ) -> (data: Data?, lastByteCount: Int) {
    let uiImage = UIImage(cgImage: image)
    var lastByteCount = 0
    for quality in qualities {
      guard let data = uiImage.jpegData(compressionQuality: quality) else { continue }
      lastByteCount = data.count
      if data.count <= maxSize {
        return (data, data.count)
      }
    }
    return (nil, lastByteCount)
  }
}
