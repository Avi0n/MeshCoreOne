import Foundation

// swiftformat:disable redundantRawValues
public enum QuickReplyPathSeparator: String, Codable, Sendable, CaseIterable, Hashable {
  // swiftlint:disable redundant_string_enum_value
  case comma = "comma"
  case arrow = "arrow"
  case space = "space"
  // swiftlint:enable redundant_string_enum_value

  public var string: String {
    switch self {
    case .comma: ","
    case .arrow: " → "
    case .space: " "
    }
  }
}

// swiftformat:enable redundantRawValues
