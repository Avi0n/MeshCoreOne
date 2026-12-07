import Foundation

public struct QuickReplyTemplate: Identifiable, Codable, Sendable, Equatable, Hashable {
  public let id: UUID
  public var kind: QuickReplyTemplateKind
  public var segments: [QuickReplySegment]

  private enum CodingKeys: String, CodingKey {
    case id
    case kind
    case segments
  }

  public init(
    id: UUID = UUID(),
    kind: QuickReplyTemplateKind? = nil,
    segments: [QuickReplySegment]
  ) {
    self.id = id
    self.kind = kind ?? (Self.containsMessageContextToken(segments) ? .messageReply : .quickMessage)
    self.segments = segments
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    segments = try container.decode([QuickReplySegment].self, forKey: .segments)
    if let rawKind = try container.decodeIfPresent(String.self, forKey: .kind) {
      guard let decodedKind = QuickReplyTemplateKind(rawValue: rawKind) else {
        throw DecodingError.dataCorruptedError(
          forKey: .kind,
          in: container,
          debugDescription: "Unknown QuickReplyTemplateKind raw value: \(rawKind)"
        )
      }
      kind = decodedKind
    } else {
      kind = Self.containsMessageContextToken(segments) ? .messageReply : .quickMessage
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(kind.rawValue, forKey: .kind)
    try container.encode(segments, forKey: .segments)
  }

  public var hasContextTokens: Bool {
    segments.contains { segment in
      if case .token = segment { return true }
      return false
    }
  }

  public var tokens: Set<QuickReplyToken> {
    Set(segments.compactMap { segment in
      if case let .token(token) = segment { return token }
      return nil
    })
  }

  public var requiresPath: Bool {
    segments.contains { segment in
      if case let .token(token) = segment { return token.requiresPath }
      return false
    }
  }

  public var requiresLocation: Bool {
    segments.contains { segment in
      if case let .token(token) = segment { return token.requiresLocation }
      return false
    }
  }

  public var requiresBattery: Bool {
    segments.contains { segment in
      if case let .token(token) = segment { return token.requiresBattery }
      return false
    }
  }

  public var usesCurrentTime: Bool {
    segments.contains { segment in
      if case let .token(token) = segment { return token.usesCurrentTime }
      return false
    }
  }

  public var isEmpty: Bool {
    for segment in segments {
      switch segment {
      case .token:
        return false
      case let .text(text):
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          return false
        }
      }
    }
    return true
  }

  public var plainText: String {
    segments.compactMap { segment in
      if case let .text(text) = segment { return text }
      return nil
    }.joined()
  }

  private static func containsMessageContextToken(_ segments: [QuickReplySegment]) -> Bool {
    segments.contains { segment in
      if case let .token(token) = segment { return token.requiresMessageContext }
      return false
    }
  }
}
