import Foundation

public enum QuickReplySegment: Codable, Sendable, Equatable, Hashable {
  case text(String)
  case token(QuickReplyToken)

  private enum CodingKeys: String, CodingKey {
    case type
    case value
  }

  // swiftformat:disable redundantRawValues
  private enum SegmentKind: String, Codable {
    // swiftlint:disable redundant_string_enum_value
    case text = "text"
    case token = "token"
    // swiftlint:enable redundant_string_enum_value
  }

  // swiftformat:enable redundantRawValues

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(SegmentKind.self, forKey: .type)
    switch kind {
    case .text:
      let text = try container.decode(String.self, forKey: .value)
      self = .text(text)
    case .token:
      let rawToken = try container.decode(String.self, forKey: .value)
      guard let token = QuickReplyToken(rawValue: rawToken) else {
        throw DecodingError.dataCorruptedError(
          forKey: .value,
          in: container,
          debugDescription: "Unknown QuickReplyToken raw value: \(rawToken)"
        )
      }
      self = .token(token)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case let .text(text):
      try container.encode(SegmentKind.text, forKey: .type)
      try container.encode(text, forKey: .value)
    case let .token(token):
      try container.encode(SegmentKind.token, forKey: .type)
      try container.encode(token.rawValue, forKey: .value)
    }
  }
}
