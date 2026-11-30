import MC1Services
import SwiftUI

/// How a payload type reads on the Live Map: a color and an SF Symbol, never color alone.
enum LiveMapPacketStyle: CaseIterable {
  case advert
  case groupText
  case directMessage
  case trace
  case ack
  case other

  init(_ type: PayloadType) {
    switch type {
    case .advert: self = .advert
    case .groupText: self = .groupText
    case .textMessage: self = .directMessage
    case .trace: self = .trace
    case .ack: self = .ack
    default: self = .other
    }
  }

  /// Payload types the filter shows or hides together.
  var payloadTypes: [PayloadType] {
    switch self {
    case .advert: [.advert]
    case .groupText: [.groupText]
    case .directMessage: [.textMessage]
    case .trace: [.trace]
    case .ack: [.ack]
    case .other: PayloadType.allCases.filter { LiveMapPacketStyle($0) == .other }
    }
  }

  var color: Color {
    switch self {
    case .advert: Color("LiveMap/Advert")
    case .groupText: Color("LiveMap/GroupText")
    case .directMessage: Color("LiveMap/DirectMessage")
    case .trace: Color("LiveMap/Trace")
    case .ack: Color("LiveMap/Ack")
    case .other: Color("LiveMap/Other")
    }
  }

  /// Relative luminance at which black and white reach equal contrast: sqrt(0.0525) - 0.05.
  private static let glyphLuminanceCrossover: Float = 0.179

  /// Black or white, whichever contrasts more with a tile of this resolved color.
  static func glyphColor(on background: Color.Resolved) -> Color {
    let luminance = 0.2126 * background.linearRed + 0.7152 * background.linearGreen + 0.0722 * background.linearBlue
    return luminance > glyphLuminanceCrossover ? .black : .white
  }

  var systemImage: String {
    switch self {
    case .advert: "dot.radiowaves.left.and.right"
    case .groupText: "bubble.left.and.bubble.right.fill"
    case .directMessage: "bubble.left.fill"
    case .trace: "point.3.connected.trianglepath.dotted"
    case .ack: "checkmark.circle.fill"
    case .other: "shippingbox.fill"
    }
  }

  /// Friendly name. A TEXT_MSG packet reads "Direct Message" here; the route type is shown separately.
  var name: String {
    switch self {
    case .advert: L10n.Tools.Tools.LiveMap.PacketType.advert
    case .groupText: L10n.Tools.Tools.LiveMap.PacketType.groupText
    case .directMessage: L10n.Tools.Tools.LiveMap.PacketType.directMessage
    case .trace: L10n.Tools.Tools.LiveMap.PacketType.trace
    case .ack: L10n.Tools.Tools.LiveMap.PacketType.ack
    case .other: L10n.Tools.Tools.LiveMap.PacketType.other
    }
  }
}
