import Foundation

public struct QuickRepliesPreferences: Codable, Sendable, Equatable {
  public var templates: [QuickReplyTemplate]
  public var pathFormat: QuickReplyPathFormat

  private enum CodingKeys: String, CodingKey {
    case templates
    case pathFormat
  }

  private struct LossyTemplate: Decodable {
    let value: QuickReplyTemplate?

    init(from decoder: Decoder) throws {
      value = try? QuickReplyTemplate(from: decoder)
    }
  }

  public init(templates: [QuickReplyTemplate], pathFormat: QuickReplyPathFormat) {
    self.templates = templates
    self.pathFormat = pathFormat
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    pathFormat = (try? container.decodeIfPresent(QuickReplyPathFormat.self, forKey: .pathFormat)) ?? .default
    if let lossy = try? container.decodeIfPresent([LossyTemplate].self, forKey: .templates) {
      templates = lossy.compactMap(\.value)
    } else {
      templates = Self.defaultTemplates
    }
  }

  private static let ackSignalTemplateID = UUID(uuidString: "A1E0B4C2-1002-4D8E-9A11-000000000002")!

  private static let legacyAckSignalSegments: [QuickReplySegment] = [
    .text("ack "),
    .token(.path),
    .text(" ("),
    .token(.hops),
    .text(", "),
    .token(.snr),
    .text(")")
  ]

  public static let defaultTemplates: [QuickReplyTemplate] = [
    QuickReplyTemplate(
      id: UUID(uuidString: "A1E0B4C2-1001-4D8E-9A11-000000000001")!,
      kind: .messageReply,
      segments: [.text("ack, "), .token(.path)]
    ),
    QuickReplyTemplate(
      id: ackSignalTemplateID,
      kind: .messageReply,
      segments: [
        .text("ack. "),
        .token(.hops),
        .text(", "),
        .token(.snr)
      ]
    ),
    QuickReplyTemplate(
      id: UUID(uuidString: "A1E0B4C2-1003-4D8E-9A11-000000000003")!,
      kind: .messageReply,
      segments: [.token(.sender), .text(" heard via "), .token(.lastHop)]
    ),
    QuickReplyTemplate(
      id: UUID(uuidString: "A1E0B4C2-1004-4D8E-9A11-000000000004")!,
      kind: .quickMessage,
      segments: [.text("test")]
    )
  ]

  public static let `default` = QuickRepliesPreferences(
    templates: defaultTemplates,
    pathFormat: .default
  )

  public func replacingUnmodifiedAckSignalTemplate() -> QuickRepliesPreferences {
    guard let replacement = Self.defaultTemplates.first(where: { $0.id == Self.ackSignalTemplateID }),
          let index = templates.firstIndex(where: {
            $0.id == Self.ackSignalTemplateID && $0.segments == Self.legacyAckSignalSegments
          }) else {
      return self
    }
    var updated = self
    updated.templates[index] = replacement
    return updated
  }
}
