import Foundation

// swiftformat:disable redundantRawValues
public enum QuickReplyTemplateKind: String, Codable, Sendable, CaseIterable, Hashable {
  // swiftlint:disable redundant_string_enum_value
  case messageReply = "messageReply"
  case quickMessage = "quickMessage"
  // swiftlint:enable redundant_string_enum_value
}

// swiftformat:enable redundantRawValues
