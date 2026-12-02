import Foundation
import ImageIO
import UIKit

/// Inline image decoding (UIKit/ImageIO). For URL classification, use
/// `MC1Services.ImageURLClassifier`.
enum ImageURLDetector {
  /// Max pixel dimension for inline image display (280pt × 3x scale)
  private static let inlineMaxPixelSize: CGFloat = 900
  private static let maxGIFFrameCount = 120
  private static let maxGIFDecodedBytes = 32 * 1024 * 1024
  private static let defaultGIFFrameDelay: TimeInterval = 0.1
  private static let minimumGIFFrameDelay: TimeInterval = 0.02
  private static let bytesPerPixelRGBA = 4

  private enum FrameStepResult {
    case continueLoop
    case exceededBudget
    case invalidDimensions
  }

  /// Decodes an image at a reduced size using ImageIO, avoiding full-resolution decode.
  static func downsampledImage(from data: Data, maxPixelSize: CGFloat = inlineMaxPixelSize) -> UIImage? {
    guard ImageHeaderDecoder.decodeValidatedDimensions(from: data) != nil else {
      return nil
    }

    let options: [CFString: Any] = [
      kCGImageSourceShouldCache: false
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
      return nil
    }
    let downsampleOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
      return nil
    }
    return UIImage(cgImage: cgImage)
  }

  /// Returns `true` if the data begins with the GIF magic bytes (`GIF8`)
  static func isGIFData(_ data: Data) -> Bool {
    guard data.count >= 4 else { return false }
    return data[data.startIndex] == 0x47 // G
      && data[data.startIndex + 1] == 0x49 // I
      && data[data.startIndex + 2] == 0x46 // F
      && data[data.startIndex + 3] == 0x38 // 8
  }

  /// Decodes animated GIF data while bounding frame count and total decoded bytes.
  static func decodeGIFImage(from data: Data) -> UIImage? {
    let sourceOptions: [CFString: Any] = [
      kCGImageSourceShouldCache: false
    ]
    guard isGIFData(data),
          let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
      return nil
    }

    let count = CGImageSourceGetCount(source)
    guard count > 1 else {
      return downsampledImage(from: data)
    }

    let frameStride = max(1, (count + maxGIFFrameCount - 1) / maxGIFFrameCount)
    let sampledFrameCount = (count + frameStride - 1) / frameStride
    guard let frame0Dimensions = ImageHeaderDecoder.decodeValidatedDimensions(from: source, at: 0) else {
      return nil
    }
    let targetMaxPixelSize = gifTargetMaxPixelSize(
      width: CGFloat(frame0Dimensions.width),
      height: CGFloat(frame0Dimensions.height),
      sampledFrameCount: sampledFrameCount
    )

    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true
    ]

    var frames: [UIImage] = []
    var totalDuration: TimeInterval = 0
    var decodedBytes = 0

    for index in Swift.stride(from: 0, to: count, by: frameStride) {
      let stepResult = autoreleasepool { () -> FrameStepResult in
        guard ImageHeaderDecoder.decodeValidatedDimensions(from: source, at: index) != nil else {
          return .invalidDimensions
        }
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary) else {
          return .continueLoop
        }
        let frameBytes = cgImage.bytesPerRow * cgImage.height
        if !frames.isEmpty, decodedBytes + frameBytes > maxGIFDecodedBytes {
          return .exceededBudget
        }
        frames.append(UIImage(cgImage: cgImage))
        decodedBytes += frameBytes

        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gifDict = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gifDict?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
          ?? gifDict?[kCGImagePropertyGIFDelayTime] as? Double
          ?? defaultGIFFrameDelay
        let clampedDelay = max(delay, minimumGIFFrameDelay)
        totalDuration += clampedDelay * Double(min(frameStride, count - index))
        return .continueLoop
      }
      switch stepResult {
      case .continueLoop:
        continue
      case .exceededBudget:
        break
      case .invalidDimensions:
        return nil
      }
      break
    }

    guard !frames.isEmpty else { return nil }
    if frames.count == 1 { return frames[0] }
    return UIImage.animatedImage(with: frames, duration: totalDuration)
  }

  private static func gifTargetMaxPixelSize(width: CGFloat, height: CGFloat, sampledFrameCount: Int) -> CGFloat {
    let maxDim = max(width, height)
    let capScale = maxDim > inlineMaxPixelSize ? inlineMaxPixelSize / maxDim : 1
    let cappedWidth = width * capScale
    let cappedHeight = height * capScale

    let estimatedBytes = Double(sampledFrameCount) * Double(cappedWidth * cappedHeight) * Double(bytesPerPixelRGBA)
    guard estimatedBytes > Double(maxGIFDecodedBytes), estimatedBytes > 0 else {
      return inlineMaxPixelSize
    }
    let budgetScale = sqrt(Double(maxGIFDecodedBytes) / estimatedBytes)
    return min(inlineMaxPixelSize, floor(max(cappedWidth, cappedHeight) * CGFloat(budgetScale)))
  }
}
