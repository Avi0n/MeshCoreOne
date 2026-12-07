import Foundation

// swiftformat:disable redundantRawValues
public enum QuickReplyZeroHopStyle: String, Codable, Sendable, CaseIterable, Hashable {
  // swiftlint:disable redundant_string_enum_value
  case direct = "direct"
  case zeroHop = "zeroHop"
  // swiftlint:enable redundant_string_enum_value

  public var wireText: String {
    switch self {
    case .direct: "direct"
    case .zeroHop: "0-hop"
    }
  }
}

// swiftformat:enable redundantRawValues
