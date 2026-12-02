import Foundation
import ImageIO

/// Shared image header decoder and source-dimension ceiling validator. Reads
/// pixel width and height without decoding the full bitmap.
enum ImageHeaderDecoder {
  static let maxSourcePixelDimension = 16384
  static let maxSourcePixelCount: Int64 = 64_000_000

  /// Returns `true` when both dimensions are positive and within source ceilings.
  static func isWithinSourcePixelLimits(width: Int, height: Int) -> Bool {
    width > 0
      && height > 0
      && max(width, height) <= maxSourcePixelDimension
      && Int64(width) * Int64(height) <= maxSourcePixelCount
  }

  /// Returns pixel width and height parsed from the image header in `data`.
  /// Returns `nil` if the bytes are not a recognized image or either
  /// dimension is missing or non-positive.
  static func decodeDimensions(from data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      return nil
    }
    return decodeDimensions(from: source, at: 0)
  }

  /// Returns pixel width and height parsed from frame `index` of `source`.
  static func decodeDimensions(from source: CGImageSource, at index: Int) -> (width: Int, height: Int)? {
    guard let props = CGImageSourceCopyPropertiesAtIndex(
            source,
            index,
            [kCGImageSourceShouldCache: false] as CFDictionary
          ) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0 else {
      return nil
    }
    return (width, height)
  }

  /// Returns pixel dimensions for `data` only when within source-pixel limits.
  static func decodeValidatedDimensions(from data: Data) -> (width: Int, height: Int)? {
    guard let dimensions = decodeDimensions(from: data),
          isWithinSourcePixelLimits(width: dimensions.width, height: dimensions.height) else {
      return nil
    }
    return dimensions
  }

  /// Returns pixel dimensions for frame `index` only when within source-pixel limits.
  static func decodeValidatedDimensions(from source: CGImageSource, at index: Int) -> (width: Int, height: Int)? {
    guard let dimensions = decodeDimensions(from: source, at: index),
          isWithinSourcePixelLimits(width: dimensions.width, height: dimensions.height) else {
      return nil
    }
    return dimensions
  }
}
