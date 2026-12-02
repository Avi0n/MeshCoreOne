import Foundation
import ImageIO
@testable import MC1
@testable import MC1Services
import Testing
import UIKit
import UniformTypeIdentifiers

struct ImageURLDetectorTests {
  // MARK: - Direct Image URL Detection

  @Test(arguments: ["jpg", "jpeg", "png", "gif", "webp", "heic"])
  func `Detects common image extensions`(ext: String) throws {
    let url = try #require(URL(string: "https://example.com/photo.\(ext)"))
    #expect(ImageURLClassifier.isDirectImageURL(url), "Should detect .\(ext)")
  }

  @Test(arguments: ["html", "pdf", "mp4", "txt", "js", "css"])
  func `Rejects non-image extensions`(ext: String) throws {
    let url = try #require(URL(string: "https://example.com/file.\(ext)"))
    #expect(!ImageURLClassifier.isDirectImageURL(url), "Should reject .\(ext)")
  }

  @Test
  func `Case insensitive extension detection`() throws {
    let url = try #require(URL(string: "https://example.com/photo.JPG"))
    #expect(ImageURLClassifier.isDirectImageURL(url))

    let urlMixed = try #require(URL(string: "https://example.com/photo.Png"))
    #expect(ImageURLClassifier.isDirectImageURL(urlMixed))
  }

  @Test
  func `Handles URLs with query parameters`() throws {
    let url = try #require(URL(string: "https://example.com/photo.jpg?width=100&height=100"))
    #expect(ImageURLClassifier.isDirectImageURL(url))
  }

  @Test
  func `Rejects URL with no extension`() throws {
    let url = try #require(URL(string: "https://example.com/photo"))
    #expect(!ImageURLClassifier.isDirectImageURL(url))
  }

  @Test
  func `Rejects empty path`() throws {
    let url = try #require(URL(string: "https://example.com/"))
    #expect(!ImageURLClassifier.isDirectImageURL(url))
  }

  // MARK: - GIF Magic Byte Detection

  @Test
  func `Detects GIF87a magic bytes`() {
    let data = Data([0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) // GIF87a
    #expect(ImageURLDetector.isGIFData(data))
  }

  @Test
  func `Detects GIF89a magic bytes`() {
    let data = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]) // GIF89a
    #expect(ImageURLDetector.isGIFData(data))
  }

  @Test
  func `Rejects non-GIF data`() {
    let pngData = Data([0x89, 0x50, 0x4E, 0x47]) // PNG header
    #expect(!ImageURLDetector.isGIFData(pngData))
  }

  @Test
  func `Rejects data shorter than 4 bytes`() {
    let data = Data([0x47, 0x49, 0x46]) // Only 3 bytes
    #expect(!ImageURLDetector.isGIFData(data))
  }

  @Test
  func `Rejects empty data`() {
    #expect(!ImageURLDetector.isGIFData(Data()))
  }

  // MARK: - Downsample

  @Test
  func `downsampledImage honors maxPixelSize`() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
    let source = renderer.image { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    let data = try #require(source.pngData())
    let downsampled = ImageURLDetector.downsampledImage(from: data, maxPixelSize: 32)
    let image = try #require(downsampled)
    #expect(max(image.size.width, image.size.height) <= 32)
  }

  @Test
  func `decodeGIFImage caps frame count, decoded bytes, and preserves total duration`() throws {
    let frameCount = 150
    let frameDelay = 0.05
    let gifData = try Self.makeAnimatedGIFData(
      frameCount: frameCount,
      size: CGSize(width: 1200, height: 1200),
      frameDelay: frameDelay
    )

    let image = try #require(ImageURLDetector.decodeGIFImage(from: gifData))
    let frames = try #require(image.images)
    #expect(frames.count <= 120)
    #expect(frames.count >= 2)
    let totalBytes = frames.reduce(0) { sum, frame in
      guard let cgImage = frame.cgImage else { return sum }
      return sum + cgImage.bytesPerRow * cgImage.height
    }
    #expect(totalBytes <= 32 * 1024 * 1024)
    #expect(abs(image.duration - Double(frameCount) * frameDelay) < 0.2)
  }

  @Test(arguments: [
    (UInt16(20000), UInt16(20000), UInt16(20000), UInt16(20000)),
    (UInt16(10000), UInt16(10000), UInt16(10000), UInt16(10000)),
    (UInt16(100), UInt16(100), UInt16(20000), UInt16(20000))
  ])
  func `decodeGIFImage rejects multi-frame GIF exceeding source pixel ceilings`(
    frame0Width: UInt16,
    frame0Height: UInt16,
    frame1Width: UInt16,
    frame1Height: UInt16
  ) {
    let gifData = Self.makeTwoFrameGIFHeaderBomb(
      frame0Width: frame0Width,
      frame0Height: frame0Height,
      frame1Width: frame1Width,
      frame1Height: frame1Height
    )
    #expect(ImageURLDetector.decodeGIFImage(from: gifData) == nil)
  }

  private static func makeTwoFrameGIFHeaderBomb(
    frame0Width: UInt16,
    frame0Height: UInt16,
    frame1Width: UInt16,
    frame1Height: UInt16
  ) -> Data {
    var data = Data("GIF89a".utf8)
    let logicalWidth = max(frame0Width, frame1Width)
    let logicalHeight = max(frame0Height, frame1Height)
    withUnsafeBytes(of: logicalWidth.littleEndian) { data.append(contentsOf: $0) }
    withUnsafeBytes(of: logicalHeight.littleEndian) { data.append(contentsOf: $0) }
    data.append(contentsOf: [0x80, 0x00, 0x00]) // 2-color GCT
    data.append(contentsOf: [0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF])

    for (width, height) in [(frame0Width, frame0Height), (frame1Width, frame1Height)] {
      data.append(0x2C) // Image Descriptor
      data.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
      withUnsafeBytes(of: width.littleEndian) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: height.littleEndian) { data.append(contentsOf: $0) }
      data.append(0x00)
      data.append(contentsOf: [0x02, 0x02, 0x44, 0x01, 0x00])
    }
    data.append(0x3B)
    return data
  }

  private static func makeAnimatedGIFData(
    frameCount: Int,
    size: CGSize,
    frameDelay: TimeInterval
  ) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frameCount, nil)
    )
    let gifProperties: [CFString: Any] = [
      kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
    ]
    CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(
      CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
    context.fill(CGRect(origin: .zero, size: size))
    let cgImage = try #require(context.makeImage())
    let frameProperties: [CFString: Any] = [
      kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frameDelay]
    ]
    for _ in 0..<frameCount {
      CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }

  // MARK: - Giphy URL Resolution

  @Test
  func `Resolves giphy.com/gifs/slug-text-ID`() throws {
    let url = try #require(URL(string: "https://giphy.com/gifs/meme-cute-penguin-UTYwlUGi5iiRHtqEgj"))
    let resolved = ImageURLClassifier.resolveImageURL(url)
    #expect(resolved?.absoluteString == "https://i.giphy.com/media/UTYwlUGi5iiRHtqEgj/giphy.gif")
  }

  @Test
  func `Resolves giphy.com/gifs/ID (no slug)`() throws {
    let url = try #require(URL(string: "https://giphy.com/gifs/UTYwlUGi5iiRHtqEgj"))
    let resolved = ImageURLClassifier.resolveImageURL(url)
    #expect(resolved?.absoluteString == "https://i.giphy.com/media/UTYwlUGi5iiRHtqEgj/giphy.gif")
  }

  @Test
  func `Resolves giphy.com/embed/ID`() throws {
    let url = try #require(URL(string: "https://giphy.com/embed/UTYwlUGi5iiRHtqEgj"))
    let resolved = ImageURLClassifier.resolveImageURL(url)
    #expect(resolved?.absoluteString == "https://i.giphy.com/media/UTYwlUGi5iiRHtqEgj/giphy.gif")
  }

  @Test
  func `Recognizes media.giphy.com as direct image URL`() throws {
    let url = try #require(URL(string: "https://media.giphy.com/media/UTYwlUGi5iiRHtqEgj/giphy.gif"))
    #expect(ImageURLClassifier.isDirectImageURL(url), "Should be detected as direct image URL via .gif extension")
  }

  @Test
  func `Recognizes i.giphy.com as direct image URL`() throws {
    let url = try #require(URL(string: "https://i.giphy.com/media/UTYwlUGi5iiRHtqEgj/giphy.gif"))
    #expect(ImageURLClassifier.isDirectImageURL(url), "Should be detected as direct image URL via .gif extension")
  }

  @Test
  func `Returns nil for non-Giphy URLs`() throws {
    let url = try #require(URL(string: "https://example.com/gifs/test-123"))
    #expect(ImageURLClassifier.resolveImageURL(url) == nil)
  }

  @Test
  func `Returns nil for Giphy URLs without valid path`() throws {
    let url = try #require(URL(string: "https://giphy.com/"))
    #expect(ImageURLClassifier.resolveImageURL(url) == nil)
  }

  @Test
  func `Resolves www.giphy.com URLs`() throws {
    let url = try #require(URL(string: "https://www.giphy.com/gifs/test-ID123"))
    let resolved = ImageURLClassifier.resolveImageURL(url)
    #expect(resolved?.absoluteString == "https://i.giphy.com/media/ID123/giphy.gif")
  }

  // MARK: - Composite Detection

  @Test
  func `isImageURL returns true for direct image URLs`() throws {
    let url = try #require(URL(string: "https://example.com/photo.png"))
    #expect(ImageURLClassifier.isImageURL(url))
  }

  @Test
  func `isImageURL returns true for resolvable Giphy URLs`() throws {
    let url = try #require(URL(string: "https://giphy.com/gifs/test-ABC123"))
    #expect(ImageURLClassifier.isImageURL(url))
  }

  @Test
  func `isImageURL returns false for non-image URLs`() throws {
    let url = try #require(URL(string: "https://example.com/page.html"))
    #expect(!ImageURLClassifier.isImageURL(url))
  }

  @Test
  func `directImageURL returns self for direct images`() throws {
    let url = try #require(URL(string: "https://example.com/photo.jpg"))
    #expect(ImageURLClassifier.directImageURL(for: url) == url)
  }

  @Test
  func `directImageURL resolves Giphy URLs`() throws {
    let url = try #require(URL(string: "https://giphy.com/gifs/funny-ABC123"))
    let resolved = ImageURLClassifier.directImageURL(for: url)
    #expect(resolved.absoluteString == "https://i.giphy.com/media/ABC123/giphy.gif")
  }
}
