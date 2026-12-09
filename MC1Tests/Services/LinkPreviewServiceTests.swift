import Foundation
import ImageIO
@testable import MC1
import os
import Testing
import UIKit

@Suite("LinkPreviewService Tests")
@MainActor
struct LinkPreviewServiceTests {
  @Test
  func `Extracts HTTPS URL from text`() {
    let text = "Check out https://example.com/article for more info"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://example.com/article")
  }

  @Test
  func `Extracts HTTP URL from text`() {
    let text = "Visit http://example.com"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.scheme == "http")
  }

  @Test
  func `Returns nil for text without URLs`() {
    let text = "Just some plain text without links"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil)
  }

  @Test
  func `Extracts first URL when multiple URLs present`() {
    let text = "First https://first.com then https://second.com"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.host == "first.com")
  }

  @Test
  func `Ignores non-HTTP schemes like tel: and mailto:`() {
    let text = "Call me at tel:+1234567890 or mailto:test@example.com"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil)
  }

  @Test
  func `Extracts URL with path and query string`() {
    let text = "Read https://example.com/blog/2024/article-title?ref=social"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.path == "/blog/2024/article-title")
    #expect(url?.query == "ref=social")
  }

  @Test
  func `Extracts URL at beginning of text`() {
    let text = "https://example.com is a great site"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://example.com")
  }

  @Test
  func `Extracts URL at end of text`() {
    let text = "Check this out: https://example.com"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://example.com")
  }

  @Test
  func `Returns nil for empty text`() {
    let text = ""
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil)
  }

  @Test
  func `Handles URL with fragment`() {
    let text = "See https://example.com/page#section"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.fragment == "section")
  }

  @Test
  func `Ignores URL-like substrings inside valid MeshSeq tokens while extracting prose URLs`() {
    let urlLikeMeshSeq = "sq1:*tM\"zcv1A.jp$WM"
    #expect(LinkPreviewService.extractAllURLs(in: urlLikeMeshSeq).isEmpty)

    let mixed = "check \(urlLikeMeshSeq) and https://docs.example.com"
    #expect(LinkPreviewService.extractAllURLs(in: mixed).map(\.absoluteString) == ["https://docs.example.com"])
  }

  // MARK: - URL in Mention Tests

  @Test
  func `Ignores URL-like text within mention brackets`() {
    let text = "Hey @[Ferret PocketMesh WCMesh.com], check this out!"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil, "WCMesh.com within @[] should not be extracted as a URL")
  }

  @Test
  func `Ignores domain-like text within mention brackets`() {
    let text = "@[Server node.example.com] says hello"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil, "node.example.com within @[] should not be extracted")
  }

  @Test
  func `Extracts real URL when mention also contains URL-like text`() {
    let text = "@[Server node.example.com] says check https://docs.example.com"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://docs.example.com")
  }

  @Test
  func `Extracts URL when no mentions present`() {
    let text = "Just a normal message with https://example.com link"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://example.com")
  }

  @Test
  func `Returns nil when only URL-like text in mention`() {
    let text = "Message from @[192.168.1.100]"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil, "IP address in mention should not be extracted")
  }

  // MARK: - Meshcore-open GIF Format Tests

  @Test
  func `Extracts Giphy URL from g: prefix message`() {
    let text = "g:JgWZYoIgjzsIQO8joZ"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://media.giphy.com/media/JgWZYoIgjzsIQO8joZ/giphy.gif")
  }

  @Test
  func `Extracts Giphy URL from g: with whitespace`() {
    let text = "  g:ABC123xyz  "
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://media.giphy.com/media/ABC123xyz/giphy.gif")
  }

  @Test
  func `Handles g: with hyphens and underscores in ID`() {
    let text = "g:my-gif_ID-123"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url?.absoluteString == "https://media.giphy.com/media/my-gif_ID-123/giphy.gif")
  }

  @Test
  func `Returns nil for g: with no ID`() {
    let text = "g:"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil)
  }

  @Test
  func `Does not match g: embedded in longer text`() {
    let text = "Check out g:ABC123 please"
    let url = LinkPreviewService.extractFirstURL(from: text)
    // Should not match because wholeMatch requires entire string
    #expect(url == nil)
  }

  @Test
  func `Does not match g: with invalid characters in ID`() {
    let text = "g:ABC 123"
    let url = LinkPreviewService.extractFirstURL(from: text)
    #expect(url == nil)
  }

  @Test
  func `extractGiphyGIFURL returns nil for plain text`() {
    #expect(LinkPreviewService.extractGiphyGIFURL(from: "hello world") == nil)
  }

  @Test
  func `extractGiphyGIFURL returns nil for regular URL`() {
    #expect(LinkPreviewService.extractGiphyGIFURL(from: "https://example.com") == nil)
  }

  // MARK: - parseHTMLMetadata (og:image scrape)

  @Test
  func `Parses a pasteboard-style head for its og image`() throws {
    let html = """
    <head>
    <meta property="og:title" content="Pasteboard">
    <meta property="og:image" content="https://gcdnb.pbrd.co/images/lZtwvIBHoO7L.jpg">
    </head>
    """
    let baseURL = try #require(URL(string: "https://pasteboard.co/lZtwvIBHoO7L.jpg"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://gcdnb.pbrd.co/images/lZtwvIBHoO7L.jpg")
  }

  @Test
  func `Prefers og image over twitter image when both are present`() throws {
    let html = """
    <head>
    <meta property="og:title" content="Imgur gallery">
    <meta property="og:image" content="https://i.imgur.com/rmwz8FJ.jpeg?fb">
    <meta name="twitter:image" content="https://i.imgur.com/different.jpeg">
    </head>
    """
    let baseURL = try #require(URL(string: "https://imgur.com/gallery/abc123"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://i.imgur.com/rmwz8FJ.jpeg?fb")
  }

  @Test
  func `Handles content attribute before property attribute`() throws {
    let html = """
    <meta content="https://example.com/hero.jpg" property="og:image">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://example.com/hero.jpg")
  }

  @Test
  func `Falls back to twitter image when no og image is present`() throws {
    let html = """
    <meta name="twitter:image" content="https://example.com/twitter-hero.jpg">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://example.com/twitter-hero.jpg")
  }

  @Test
  func `Resolves a relative og image URL against the page URL`() throws {
    let html = """
    <meta property="og:image" content="/images/hero.jpg">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://example.com/images/hero.jpg")
  }

  @Test
  func `Unescapes HTML entities in a multi param og image URL`() throws {
    let html = """
    <meta property="og:image" content="https://example.com/img.jpg?a=1&amp;b=2">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.imageURL?.absoluteString == "https://example.com/img.jpg?a=1&b=2")
  }

  @Test
  func `Returns nil when the page has no metadata tags`() throws {
    let html = "<head><meta charset=\"utf-8\"></head>"
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result == nil)
  }

  @Test
  func `Falls back to document title with attributes, collapsed whitespace, numeric entities, and 512 char cap`() throws {
    let longSuffix = String(repeating: "x", count: 600)
    let html = """
    <head>
    <title data-rh="true">
      Hello   &#x2713;
      &amp;lt;world&amp;#39;s&#32; \(longSuffix)
    </title>
    </head>
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = try #require(LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL))
    let title = try #require(result.title)
    #expect(title.hasPrefix("Hello ✓ &lt;world&#39;s "))
    #expect(title.count == LinkPreviewHTMLParser.maxTitleLength)
  }

  @Test
  func `Selects raster link icons by priority while skipping SVG and mask icons`() throws {
    let html = """
    <head>
    <link rel="mask-icon" href="/mask.svg" color="#000">
    <link rel="icon" type="image/svg+xml" href="/vector.svg">
    <link rel="icon" href="/fallback.svg?v=2">
    <link rel="shortcut icon" href="/favicon.png">
    <link rel="apple-touch-icon" href="/apple-touch.png">
    </head>
    """
    let baseURL = try #require(URL(string: "https://example.com/sub/page"))
    let result = try #require(LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL))
    #expect(result.iconURL?.absoluteString == "https://example.com/apple-touch.png")
  }

  @Test
  func `Unquoted og attributes are parsed and linear scan resists 512 KB unclosed meta tags`() throws {
    let baseURL = try #require(URL(string: "https://example.com"))
    let unquoted = try #require(LinkPreviewService.parseHTMLMetadata(
      "<meta property=og:title content=Short><meta property=og:image content=https://example.com/a.jpg>",
      baseURL: baseURL
    ))
    #expect(unquoted.title == "Short")
    #expect(unquoted.imageURL?.absoluteString == "https://example.com/a.jpg")

    let hostile = String(repeating: "<meta ", count: 85000)
    let start = ContinuousClock.now
    let hostileResult = LinkPreviewService.parseHTMLMetadata(hostile, baseURL: baseURL)
    let elapsed = start.duration(to: .now)
    #expect(hostileResult == nil)
    #expect(elapsed < .seconds(1))
  }

  @Test
  func `Extracts the og title alongside the og image`() throws {
    let html = """
    <head>
    <meta property="og:title" content="Ben &amp; Jerry">
    <meta property="og:image" content="https://example.com/hero.jpg">
    </head>
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.title == "Ben & Jerry")
    #expect(result?.imageURL?.absoluteString == "https://example.com/hero.jpg")
  }

  @Test
  func `Returns a title-only result when the page has og title but no image`() throws {
    let html = """
    <meta property="og:title" content="Title only page">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result?.title == "Title only page")
    #expect(result?.imageURL == nil)
  }

  @Test
  func `Drops a non-HTTP og image URL`() throws {
    let html = """
    <meta property="og:image" content="file:///etc/passwd">
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL)
    #expect(result == nil)
  }

  @Test
  func `Preserves > inside quoted meta attributes and skips prefix-matched custom tags`() throws {
    let html = """
    <head>
    <meta-info property="og:title" content="Ignored">
    <meta property="og:title" content="Settings > Bluetooth">
    <meta name="twitter:title" content="A -> B">
    </head>
    """
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let result = try #require(LinkPreviewService.parseHTMLMetadata(html, baseURL: baseURL))
    #expect(result.title == "Settings > Bluetooth")
  }

  @Test
  func `Unclosed <title> tags scan linearly and subsequent closed title still parses`() throws {
    let baseURL = try #require(URL(string: "https://example.com/page"))
    let unclosed = String(repeating: "<title> ", count: 4000)
    let start = ContinuousClock.now
    let unclosedResult = LinkPreviewService.parseHTMLMetadata(unclosed, baseURL: baseURL)
    let elapsed = start.duration(to: .now)
    #expect(unclosedResult == nil)
    #expect(elapsed < .seconds(1))

    let padding = String(repeating: "a", count: 6000)
    let recoveredHTML = "<title>\(padding)<title>Final Title</title>"
    let recovered = try #require(LinkPreviewService.parseHTMLMetadata(recoveredHTML, baseURL: baseURL))
    #expect(recovered.title == "Final Title")
  }

  // MARK: - scrapeHTMLMetadata (URLProtocol-stubbed)

  @Test
  func `scrapeHTMLMetadata parses og tags from a stubbed HTML page`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [HTMLPageURLProtocol.self]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/page"))
    let result = await service.scrapeHTMLMetadata(for: url)
    #expect(result?.title == "Stubbed page")
    #expect(result?.imageURL?.absoluteString == "https://example.com/hero.jpg")
  }

  @Test
  func `scrapeHTMLMetadata rejects a non-HTML mime type`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [NonImageMimeURLProtocol.self]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/page"))
    let result = await service.scrapeHTMLMetadata(for: url)
    #expect(result == nil)
  }

  // MARK: - loadImageData orchestration (URLProtocol-stubbed)

  @Test
  func `loadImageData rejects a redirect to a private host`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RedirectToPrivateHostURLProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/photo.jpg"))
    let data = await service.loadImageData(from: url)
    #expect(data == nil)
  }

  @Test(arguments: [
    ("http://meshpic.org/image/SVc", "https://meshpic.org/image/SVc"),
    ("http://meshpic.org:80/image/SVc?x=1", "https://meshpic.org/image/SVc?x=1"),
    ("http://meshpic.org:8080/a.jpg", "https://meshpic.org:8080/a.jpg"),
    ("HTTP://meshpic.org/image/SVc", "https://meshpic.org/image/SVc")
  ])
  func `loadImageData fetches the HTTPS form of an image URL`(input: String, requestURL: String) async throws {
    let stub: UpgradedJPEGURLProtocol.Type
    switch requestURL {
    case MeshpicImageHTTPSProtocol.acceptedAbsoluteString:
      stub = MeshpicImageHTTPSProtocol.self
    case MeshpicQueryHTTPSProtocol.acceptedAbsoluteString:
      stub = MeshpicQueryHTTPSProtocol.self
    case MeshpicPort8080HTTPSProtocol.acceptedAbsoluteString:
      stub = MeshpicPort8080HTTPSProtocol.self
    default:
      Issue.record("No JPEG stub for \(requestURL)")
      return
    }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [stub]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: input))
    let data = await service.loadImageData(from: url)
    let image = try #require(data.flatMap(UIImage.init(data:)))
    #expect(image.size.width > 0)
  }

  @Test
  func `loadImageData follows a cleartext redirect as HTTPS`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RedirectToPublicIPURLProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: RedirectToPublicIPURLProtocol.pageURL))
    let data = await service.loadImageData(from: url)
    let image = try #require(data.flatMap(UIImage.init(data:)))
    #expect(image.size.width > 0)
  }

  @Test
  func `loadImageData cancels a redirect to the cleartext form of the responded URL`() async throws {
    RedirectToCleartextSameURLProtocol.hits.withLock { $0 = 0 }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RedirectToCleartextSameURLProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: RedirectToCleartextSameURLProtocol.pageURL))
    let data = await service.loadImageData(from: url)
    #expect(data == nil)
  }

  @Test
  func `loadImageData rejects an oversized expected content length`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OversizedImageURLProtocol.self]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/huge.jpg"))
    let data = await service.loadImageData(from: url)
    #expect(data == nil)
  }

  @Test
  func `loadImageData rejects a non image mime type`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [NonImageMimeURLProtocol.self]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/not-an-image.jpg"))
    let data = await service.loadImageData(from: url)
    #expect(data == nil)
  }

  @Test
  func `loadImageData returns decoded data for a valid image`() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ValidImageURLProtocol.self]
    let session = URLSession(configuration: config)
    let service = LinkPreviewService(scrapeSession: session)

    let url = try #require(URL(string: "https://example.com/photo.jpg"))
    let data = await service.loadImageData(from: url)
    let image = try #require(data.flatMap(UIImage.init(data:)))
    #expect(image.size.width > 0)
  }
}

/// A real, decodable JPEG produced by the platform encoder, so tests that
/// assert a fetch was refused can't pass merely because the payload was
/// undecodable, and positive controls have genuine image bytes to decode.
private let jpegFixture: Data = {
  let size = CGSize(width: 4, height: 4)
  let image = UIGraphicsImageRenderer(size: size).image { context in
    UIColor.red.setFill()
    context.fill(CGRect(origin: .zero, size: size))
  }
  return image.jpegData(compressionQuality: 1.0)!
}()

/// Redirects the initial request to a loopback-literal target via the real
/// URL Loading System redirect flow (`wasRedirectedTo:redirectResponse:`),
/// so a test using the production `RedirectSafetyDelegate` proves the
/// redirect hop is refused rather than followed. If the redirect were
/// followed despite being unsafe, the private-host leg would answer with a
/// valid image and the test would fail.
private final class RedirectToPrivateHostURLProtocol: URLProtocol {
  static let privateTarget = "http://127.0.0.1/secret.jpg"

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }

    if url.host == "127.0.0.1" {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/jpeg"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      // A real decodable JPEG: if the redirect guard failed and this leg
      // were fetched, loadImageData would return data and the test would
      // fail, rather than passing because the payload couldn't decode.
      client?.urlProtocol(self, didLoad: jpegFixture)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    let redirectRequest = URLRequest(url: URL(string: Self.privateTarget)!)
    let redirectResponse = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": Self.privateTarget]
    )!
    // Deliver the 302 through the normal response path too: if the
    // delegate declines the redirect, the loading system needs an already
    // "finished" load to resolve the task promptly with the redirect
    // response, rather than sitting until the request timeout elapses.
    client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: redirectResponse)
    client?.urlProtocol(self, didReceive: redirectResponse, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Answers with a `Content-Length` above `imageByteCap` so the pre-download
/// size guard rejects the fetch before any body bytes are streamed.
private final class OversizedImageURLProtocol: URLProtocol {
  private static let oversizedByteCount = 3 * 1024 * 1024

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: [
        "Content-Type": "image/jpeg",
        "Content-Length": "\(Self.oversizedByteCount)"
      ]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: jpegFixture)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Serves a small, genuinely decodable JPEG so the happy path proves
/// `loadImageData` actually returns image data when nothing is wrong.
private final class ValidImageURLProtocol: URLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "image/jpeg"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: jpegFixture)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Serves a small HTML page carrying `og:title` and `og:image` tags for the
/// `scrapeHTMLMetadata` network-path tests.
private final class HTMLPageURLProtocol: URLProtocol {
  static let html = """
  <head>
  <meta property="og:title" content="Stubbed page">
  <meta property="og:image" content="https://example.com/hero.jpg">
  </head>
  """

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/html; charset=utf-8"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(Self.html.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Answers a `.jpg`-path request with a non-image body, standing in for an
/// og:image URL that doesn't actually serve image bytes.
private final class NonImageMimeURLProtocol: URLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/plain"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("nope".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Separate subclasses so a parallel case cannot accept another case's URL.
private class UpgradedJPEGURLProtocol: URLProtocol {
  class var acceptedAbsoluteString: String {
    ""
  }

  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url, url.absoluteString == Self.acceptedAbsoluteString else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "image/jpeg"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: jpegFixture)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class MeshpicImageHTTPSProtocol: UpgradedJPEGURLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class var acceptedAbsoluteString: String {
    "https://meshpic.org/image/SVc"
  }
}

private final class MeshpicQueryHTTPSProtocol: UpgradedJPEGURLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class var acceptedAbsoluteString: String {
    "https://meshpic.org/image/SVc?x=1"
  }
}

private final class MeshpicPort8080HTTPSProtocol: UpgradedJPEGURLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class var acceptedAbsoluteString: String {
    "https://meshpic.org:8080/a.jpg"
  }
}

private final class RedirectToPublicIPURLProtocol: URLProtocol {
  static let pageURL = "https://example.com/photo.jpg"
  static let location = "http://9.9.9.9:80/photo.jpg"
  static let followedURL = "https://9.9.9.9/photo.jpg"

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }

    if url.absoluteString == Self.followedURL {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/jpeg"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: jpegFixture)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    guard url.absoluteString == Self.pageURL, let locationURL = URL(string: Self.location) else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }

    let redirectRequest = URLRequest(url: locationURL)
    let redirectResponse = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": Self.location]
    )!
    // Finishing this 302 would complete the task before `isSafe` accepts the hop.
    client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: redirectResponse)
  }

  override func stopLoading() {}
}

/// A second request returns a JPEG so a followed hop fails the nil expectation.
/// The 302 is finished because a declined hop otherwise waits out the timeout.
private final class RedirectToCleartextSameURLProtocol: URLProtocol {
  static let pageURL = "https://example.com/photo.jpg"
  static let location = "http://example.com/photo.jpg"
  static let hits = OSAllocatedUnfairLock(initialState: 0)

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }

    let hit = Self.hits.withLock { state -> Int in
      state += 1
      return state
    }
    if hit > 1 {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/jpeg"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: jpegFixture)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    guard let locationURL = URL(string: Self.location) else { return }
    let redirectRequest = URLRequest(url: locationURL)
    let redirectResponse = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": Self.location]
    )!
    client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: redirectResponse)
    client?.urlProtocol(self, didReceive: redirectResponse, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

// MARK: - fitToMaxSize / ImageIO Compression Tests

extension LinkPreviewServiceTests {
  private func makeNoisePNGData(width: Int, height: Int) -> Data? {
    let bytesPerPixel = 4
    var pixels = Data(count: width * height * bytesPerPixel)
    pixels.withUnsafeMutableBytes { rawBuffer in
      guard let ptr = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
      var state: UInt64 = 0x9E37_79B9_7F4A_7C15
      for pixelIndex in 0..<(width * height) {
        let base = pixelIndex * bytesPerPixel
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        ptr[base] = UInt8(truncatingIfNeeded: state >> 56)
        ptr[base + 1] = UInt8(truncatingIfNeeded: state >> 48)
        ptr[base + 2] = UInt8(truncatingIfNeeded: state >> 40)
        ptr[base + 3] = 0xFF
      }
    }
    guard let provider = CGDataProvider(data: pixels as CFData),
          let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * bytesPerPixel,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return UIImage(cgImage: cgImage).pngData()
  }

  @Test
  func `fitToMaxSize returns nil for non-image payloads of any size`() {
    let service = LinkPreviewService()
    let smallGarbage = Data("not-an-image".utf8)
    let largeGarbage = Data(repeating: 0x41, count: 600 * 1024)

    #expect(service.fitToMaxSize(nil) == nil)
    #expect(service.fitToMaxSize(smallGarbage) == nil)
    #expect(service.fitToMaxSize(largeGarbage) == nil)
  }

  @Test
  func `fitToMaxSize keeps valid small images unchanged`() {
    let service = LinkPreviewService()
    let output = service.fitToMaxSize(jpegFixture)
    #expect(output == jpegFixture)
  }

  @Test
  func `fitToMaxSize compresses oversized image under 500 KB without Retina upscaling`() throws {
    let service = LinkPreviewService()
    let originalWidth = 1200
    let originalHeight = 900
    let pngData = try #require(makeNoisePNGData(width: originalWidth, height: originalHeight))
    #expect(pngData.count > 500 * 1024)

    let output = try #require(service.fitToMaxSize(pngData))
    #expect(output.count <= 500 * 1024)

    let dims = try #require(ImageHeaderDecoder.decodeDimensions(from: output))
    #expect(dims.width <= originalWidth)
    #expect(dims.height <= originalHeight)
  }

  @Test
  func `fitToMaxSize bounds pixel dimensions above 2000px even when under 500 KB`() throws {
    let service = LinkPreviewService()
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 2400), format: format)
    let data = renderer.jpegData(withCompressionQuality: 0.2) { context in
      UIColor.systemBlue.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 2400, height: 2400))
    }
    #expect(data.count <= 500 * 1024)

    let output = try #require(service.fitToMaxSize(data))
    #expect(output.count <= 500 * 1024)
    let dims = try #require(ImageHeaderDecoder.decodeDimensions(from: output))
    #expect(max(dims.width, dims.height) <= 2000)
  }

  @Test
  func `Rejects extreme source image dimensions before ImageIO decode`() {
    let bombData = makePNGHeader(width: 50000, height: 50000)
    let service = LinkPreviewService()
    #expect(service.fitToMaxSize(bombData) == nil)
    #expect(ImageURLDetector.downsampledImage(from: bombData) == nil)
  }

  // MARK: - Hardened fetchMetadata Integration Tests

  @Test(arguments: ["http://127.0.0.1/secret", "http://100.64.0.1/secret"])
  func `fetchMetadata blocks 3xx redirects to private hosts and ignores 3xx HTML body`(target: String) async throws {
    let scope = UUID().uuidString
    RedirectBlockedTargetProtocol.reset(scope: scope, redirectTarget: target)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RedirectBlockedTargetProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let startURL = try #require(URL(string: "https://9.9.9.9/\(scope)/start"))
    let metadata = await service.fetchMetadata(for: startURL)
    #expect(metadata == nil)
    #expect(RedirectBlockedTargetProtocol.requestedPrivateHost(scope: scope) == false)
  }

  @Test
  func `fetchMetadata enforces 5-hop redirect limit`() async throws {
    let scope = UUID().uuidString
    RedirectLoopProtocol.reset(scope: scope)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RedirectLoopProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let startURL = try #require(URL(string: "https://9.9.9.9/\(scope)/hop-0"))
    let metadata = await service.fetchMetadata(for: startURL)
    #expect(metadata == nil)
    #expect(RedirectLoopProtocol.requestCount(scope: scope) == 6)
  }

  @Test
  func `fetchMetadata blocks private subresources while preserving safe title`() async throws {
    let scope = UUID().uuidString
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PrivateSubresourcePageProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let startURL = try #require(URL(string: "https://9.9.9.9/\(scope)/page"))
    let fetched = await service.fetchMetadata(for: startURL)
    let metadata = try #require(fetched)
    #expect(metadata.title == "Safe Page Title")
    #expect(metadata.imageData == nil)
    #expect(metadata.iconData == nil)
  }

  @Test
  func `fetchMetadata resolves post-redirect relative URLs, handles >512 KB HTML, and downsamples icons`() async throws {
    let scope = UUID().uuidString
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LargePageAndRedirectAssetsProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let startURL = try #require(URL(string: "https://9.9.9.9/\(scope)/landing"))
    let fetched = await service.fetchMetadata(for: startURL)
    let metadata = try #require(fetched)
    #expect(metadata.title == "Post Redirect Title")
    #expect(metadata.imageData != nil)

    let iconData = try #require(metadata.iconData)
    #expect(iconData.count <= LinkPreviewService.maxIconSize)
    let iconDims = try #require(ImageHeaderDecoder.decodeDimensions(from: iconData))
    #expect(max(iconDims.width, iconDims.height) <= LinkPreviewService.maxIconPixelDimension)
  }

  @Test
  func `fetchMetadata accepts direct image responses without image file extension`() async throws {
    let scope = UUID().uuidString
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ValidImageURLProtocol.self]
    let session = URLSession(configuration: config, delegate: RedirectSafetyDelegate(), delegateQueue: nil)
    let service = LinkPreviewService(scrapeSession: session)

    let imageURL = try #require(URL(string: "https://9.9.9.9/\(scope)/raw-image"))
    let fetched = await service.fetchMetadata(for: imageURL)
    let metadata = try #require(fetched)
    #expect(metadata.title == nil)
    #expect(metadata.iconData == nil)
    let decoded = try #require(metadata.imageData.flatMap(UIImage.init(data:)))
    #expect(decoded.size.width > 0)
  }

  private func makePNGHeader(width: UInt32, height: UInt32) -> Data {
    var ihdrPayload = Data()
    withUnsafeBytes(of: width.bigEndian) { ihdrPayload.append(contentsOf: $0) }
    withUnsafeBytes(of: height.bigEndian) { ihdrPayload.append(contentsOf: $0) }
    ihdrPayload.append(contentsOf: [8, 2, 0, 0, 0])

    var chunkTypeAndData = Data("IHDR".utf8)
    chunkTypeAndData.append(ihdrPayload)
    let crc = crc32(chunkTypeAndData)

    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    var length = UInt32(ihdrPayload.count).bigEndian
    withUnsafeBytes(of: &length) { png.append(contentsOf: $0) }
    png.append(chunkTypeAndData)
    var crcBE = crc.bigEndian
    withUnsafeBytes(of: &crcBE) { png.append(contentsOf: $0) }
    return png
  }

  private func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
      crc ^= UInt32(byte)
      for _ in 0..<8 {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
      }
    }
    return crc ^ 0xFFFF_FFFF
  }
}

private final class RedirectBlockedTargetProtocol: URLProtocol {
  private static let state = OSAllocatedUnfairLock(initialState: [String: (target: String, hitPrivate: Bool)]())

  static func reset(scope: String, redirectTarget: String) {
    state.withLock { $0[scope] = (redirectTarget, false) }
  }

  static func requestedPrivateHost(scope: String) -> Bool {
    state.withLock { $0[scope]?.hitPrivate ?? false }
  }

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    if url.host == "127.0.0.1" || url.host == "100.64.0.1" {
      Self.state.withLock { dict in
        for key in dict.keys {
          dict[key]?.hitPrivate = true
        }
      }
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "text/html"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data("<title>Leaked</title>".utf8))
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    let scope = url.pathComponents.dropFirst().first ?? ""
    let targetString = Self.state.withLock { $0[scope]?.target } ?? "http://127.0.0.1/secret"
    let targetURL = URL(string: targetString)!
    let response = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/html", "Location": targetString]
    )!
    client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("<title>Should Never Parse</title>".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class RedirectLoopProtocol: URLProtocol {
  private static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

  static func reset(scope: String) {
    counts.withLock { $0[scope] = 0 }
  }

  static func requestCount(scope: String) -> Int {
    counts.withLock { $0[scope] ?? 0 }
  }

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let scope = url.pathComponents.dropFirst().first ?? ""
    let count = Self.counts.withLock { dict -> Int in
      let next = (dict[scope] ?? 0) + 1
      dict[scope] = next
      return next
    }
    let nextURL = URL(string: "https://9.9.9.9/\(scope)/hop-\(count)")!
    let response = HTTPURLResponse(
      url: url,
      statusCode: 302,
      httpVersion: "HTTP/1.1",
      headerFields: ["Location": nextURL.absoluteString]
    )!
    client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
    if count >= 6 {
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

private final class PrivateSubresourcePageProtocol: URLProtocol {
  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let html = """
    <head>
    <meta property="og:title" content="Safe Page Title">
    <meta property="og:image" content="http://127.0.0.1/private.jpg">
    <link rel="icon" href="http://169.254.169.254/latest/icon.png">
    </head>
    """
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "text/html; charset=utf-8"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(html.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class LargePageAndRedirectAssetsProtocol: URLProtocol {
  private static let largeIconPNG: Data = {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
    let image = renderer.image { ctx in
      UIColor.systemGreen.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
    }
    return image.pngData()!
  }()

  // swiftlint:disable:next static_over_final_class
  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  // swiftlint:disable:next static_over_final_class
  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let scope = url.pathComponents.dropFirst().first ?? ""

    if url.lastPathComponent == "landing" {
      let dest = URL(string: "https://9.9.9.9/\(scope)/nested/article.html")!
      let redirect = HTTPURLResponse(
        url: url,
        statusCode: 302,
        httpVersion: "HTTP/1.1",
        headerFields: ["Location": dest.absoluteString]
      )!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: dest), redirectResponse: redirect)
      return
    }

    if url.lastPathComponent == "article.html" {
      let head = """
      <head>
      <title>Post Redirect Title</title>
      <meta property="og:image" content="hero.jpg">
      <link rel="icon" href="icon.png">
      </head>
      """
      let padding = Data(repeating: 0x20, count: 600 * 1024)
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: [
          "Content-Type": "text/html; charset=utf-8",
          "Content-Length": "\(head.utf8.count + padding.count)"
        ]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(head.utf8) + padding)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if url.path.hasSuffix("/nested/hero.jpg") {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/jpeg"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: jpegFixture)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if url.path.hasSuffix("/nested/icon.png") {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/png"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Self.largeIconPNG)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
  }

  override func stopLoading() {}
}
