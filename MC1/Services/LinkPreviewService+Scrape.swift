import Foundation

extension LinkPreviewService {
  enum PageFetchResult {
    case html(LinkPreviewHTMLParser.Metadata)
    case directImage(Data)
  }

  private static let htmlScrapeByteCap = 512 * 1024
  private static let imageByteCap = 2 * 1024 * 1024
  private static let iconByteCap = 256 * 1024
  private static let htmlScrapeTimeout: TimeInterval = 5
  private static let imageFetchTimeout: TimeInterval = 5
  private static let iconFetchTimeout: TimeInterval = 2
  private static let scrapeResourceTimeout: TimeInterval = 15
  private static let httpPort = 80
  private static let httpSuccessRange = 200...299

  private static let scrapeUserAgent = "MC1LinkPreview/1.0"
  private static let userAgentHTTPHeaderField = "User-Agent"

  private static let imageMimePrefix = "image/"
  private static let svgMimeSubstring = "svg"
  private static let htmlMimeSubstring = "html"

  /// App-lifetime ephemeral session with cookies, cache, and credentials disabled
  /// and every redirect validated by `RedirectSafetyDelegate`.
  static let sharedScrapeSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = scrapeResourceTimeout
    return URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
  }()

  func fetchPageOrDirectImage(for url: URL) async -> PageFetchResult? {
    let requestURL = Self.httpsScrapeURL(for: url)
    var request = URLRequest(url: requestURL)
    request.timeoutInterval = Self.htmlScrapeTimeout
    request.setValue(Self.scrapeUserAgent, forHTTPHeaderField: Self.userAgentHTTPHeaderField)

    let bytes: URLSession.AsyncBytes
    let response: URLResponse
    do {
      (bytes, response) = try await scrapeSession.bytes(for: request)
    } catch {
      logger.debug("Metadata fetch failed for \(url): \(error.localizedDescription)")
      return nil
    }
    defer { bytes.task.cancel() }

    guard let httpResponse = response as? HTTPURLResponse,
          Self.httpSuccessRange.contains(httpResponse.statusCode),
          let mimeType = httpResponse.mimeType else {
      return nil
    }

    let finalURL = httpResponse.url ?? requestURL
    let lowercasedMime = mimeType.lowercased()

    if lowercasedMime.contains(Self.htmlMimeSubstring) {
      guard let streamed = await Self.streamBytes(
        from: bytes,
        expectedContentLength: httpResponse.expectedContentLength,
        byteCap: Self.htmlScrapeByteCap,
        stopAtCap: true
      ) else {
        return nil
      }

      let html = if streamed.truncated {
        String(decoding: streamed.data, as: UTF8.self)
      } else {
        String(data: streamed.data, encoding: .utf8) ?? String(data: streamed.data, encoding: .isoLatin1)
      }
      guard let html, let parsed = Self.parseHTMLMetadata(html, baseURL: finalURL) else {
        return nil
      }
      return .html(parsed)
    }

    if Self.isRasterImageMime(lowercasedMime) {
      guard let streamed = await Self.streamBytes(
        from: bytes,
        expectedContentLength: httpResponse.expectedContentLength,
        byteCap: Self.imageByteCap,
        stopAtCap: false
      ), let fitted = fitToMaxSize(streamed.data) else {
        return nil
      }
      return .directImage(fitted)
    }

    return nil
  }

  func scrapeHTMLMetadata(for url: URL) async -> LinkPreviewHTMLParser.Metadata? {
    guard case let .html(metadata) = await fetchPageOrDirectImage(for: url) else {
      return nil
    }
    return metadata
  }

  /// Drops port 80 so an upgraded URL is not fetched on the HTTP default port.
  static func httpsScrapeURL(for url: URL) -> URL {
    guard let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url
    }
    components.scheme = "https"
    if components.port == Self.httpPort {
      components.port = nil
    }
    return components.url ?? url
  }

  static func parseHTMLMetadata(_ html: String, baseURL: URL) -> LinkPreviewHTMLParser.Metadata? {
    LinkPreviewHTMLParser.parse(html, baseURL: baseURL)
  }

  func loadImageData(from url: URL) async -> Data? {
    guard let data = await fetchBoundedRasterImage(
      for: url,
      timeout: Self.imageFetchTimeout,
      byteCap: Self.imageByteCap
    ) else {
      return nil
    }
    return fitToMaxSize(data)
  }

  func loadIconData(from url: URL) async -> Data? {
    guard let data = await fetchBoundedRasterImage(
      for: url,
      timeout: Self.iconFetchTimeout,
      byteCap: Self.iconByteCap
    ) else {
      return nil
    }
    return fitToMaxSize(data, maxBytes: Self.maxIconSize, maxPixelDimension: Self.maxIconPixelDimension)
  }

  private func fetchBoundedRasterImage(for url: URL, timeout: TimeInterval, byteCap: Int) async -> Data? {
    var request = URLRequest(url: Self.httpsScrapeURL(for: url))
    request.timeoutInterval = timeout
    request.setValue(Self.scrapeUserAgent, forHTTPHeaderField: Self.userAgentHTTPHeaderField)

    let bytes: URLSession.AsyncBytes
    let response: URLResponse
    do {
      (bytes, response) = try await scrapeSession.bytes(for: request)
    } catch {
      logger.debug("Bounded image fetch failed for \(url): \(error.localizedDescription)")
      return nil
    }
    defer { bytes.task.cancel() }

    guard let httpResponse = response as? HTTPURLResponse,
          Self.httpSuccessRange.contains(httpResponse.statusCode),
          let mimeType = httpResponse.mimeType,
          Self.isRasterImageMime(mimeType.lowercased()) else {
      return nil
    }

    return await Self.streamBytes(
      from: bytes,
      expectedContentLength: httpResponse.expectedContentLength,
      byteCap: byteCap,
      stopAtCap: false
    )?.data
  }

  private static func isRasterImageMime(_ lowercasedMime: String) -> Bool {
    lowercasedMime.hasPrefix(imageMimePrefix) && !lowercasedMime.contains(svgMimeSubstring)
  }

  private static func streamBytes(
    from bytes: URLSession.AsyncBytes,
    expectedContentLength: Int64,
    byteCap: Int,
    stopAtCap: Bool
  ) async -> (data: Data, truncated: Bool)? {
    if !stopAtCap, expectedContentLength > Int64(byteCap) {
      return nil
    }

    var data = Data()
    if expectedContentLength > 0 {
      data.reserveCapacity(min(Int(expectedContentLength), byteCap))
    }

    do {
      for try await byte in bytes {
        if stopAtCap, data.count >= byteCap {
          return (data, true)
        }
        data.append(byte)
        if !stopAtCap, data.count > byteCap {
          return nil
        }
      }
    } catch {
      return nil
    }

    return (data, false)
  }
}
