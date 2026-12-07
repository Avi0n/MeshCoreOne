import Foundation

public struct QuickReplyPathFormat: Codable, Sendable, Equatable, Hashable {
  public var separator: QuickReplyPathSeparator
  public var uppercaseHex: Bool
  public var zeroHopStyle: QuickReplyZeroHopStyle

  public static let `default` = QuickReplyPathFormat(
    separator: .comma,
    uppercaseHex: true,
    zeroHopStyle: .direct
  )

  private enum CodingKeys: String, CodingKey {
    case separator
    case uppercaseHex
    case zeroHopStyle
  }

  public init(
    separator: QuickReplyPathSeparator = .comma,
    uppercaseHex: Bool = true,
    zeroHopStyle: QuickReplyZeroHopStyle = .direct
  ) {
    self.separator = separator
    self.uppercaseHex = uppercaseHex
    self.zeroHopStyle = zeroHopStyle
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    separator = (try? container.decodeIfPresent(String.self, forKey: .separator))
      .flatMap(QuickReplyPathSeparator.init(rawValue:)) ?? Self.default.separator
    uppercaseHex = (try? container.decodeIfPresent(Bool.self, forKey: .uppercaseHex))
      ?? Self.default.uppercaseHex
    zeroHopStyle = (try? container.decodeIfPresent(String.self, forKey: .zeroHopStyle))
      .flatMap(QuickReplyZeroHopStyle.init(rawValue:)) ?? Self.default.zeroHopStyle
  }
}
