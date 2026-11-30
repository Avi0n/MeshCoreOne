import MC1Services
import SwiftUI

/// How a payload type reads on the Live Map: a color and an SF Symbol, never color alone.
enum LiveMapPacketStyle: CaseIterable {
  case advert
  case groupText
  case directMessage
  case trace
  case ack
  case request
  case response
  case groupData
  case anonRequest
  case path
  case multipart
  case control
  case rawCustom
  case unknown

  init(_ type: PayloadType) {
    switch type {
    case .advert: self = .advert
    case .groupText: self = .groupText
    case .textMessage: self = .directMessage
    case .trace: self = .trace
    case .ack: self = .ack
    case .request: self = .request
    case .response: self = .response
    case .groupData: self = .groupData
    case .anonRequest: self = .anonRequest
    case .path: self = .path
    case .multipart: self = .multipart
    case .control: self = .control
    case .rawCustom: self = .rawCustom
    case .unknown: self = .unknown
    }
  }

  /// The payload type the filter shows or hides.
  var payloadTypes: [PayloadType] {
    switch self {
    case .advert: [.advert]
    case .groupText: [.groupText]
    case .directMessage: [.textMessage]
    case .trace: [.trace]
    case .ack: [.ack]
    case .request: [.request]
    case .response: [.response]
    case .groupData: [.groupData]
    case .anonRequest: [.anonRequest]
    case .path: [.path]
    case .multipart: [.multipart]
    case .control: [.control]
    case .rawCustom: [.rawCustom]
    case .unknown: [.unknown]
    }
  }

  var color: Color {
    switch self {
    case .advert: Color("LiveMap/Advert")
    case .groupText: Color("LiveMap/GroupText")
    case .directMessage: Color("LiveMap/DirectMessage")
    case .trace: Color("LiveMap/Trace")
    case .ack: Color("LiveMap/Ack")
    case .request: Color("LiveMap/Request")
    case .response: Color("LiveMap/Response")
    case .groupData: Color("LiveMap/GroupData")
    case .anonRequest: Color("LiveMap/AnonRequest")
    case .path: Color("LiveMap/Path")
    case .multipart: Color("LiveMap/Multipart")
    case .control: Color("LiveMap/Control")
    case .rawCustom: Color("LiveMap/RawCustom")
    case .unknown: Color("LiveMap/Unknown")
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
    case .request: "arrow.up.circle.fill"
    case .response: "arrow.down.circle.fill"
    case .groupData: "square.stack.3d.up.fill"
    case .anonRequest: "person.crop.circle.badge.questionmark"
    case .path: "point.topleft.down.to.point.bottomright.curvepath"
    case .multipart: "square.split.2x2"
    case .control: "slider.horizontal.3"
    case .rawCustom: "curlybraces"
    case .unknown: "questionmark.circle.fill"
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
    case .request: L10n.Tools.Tools.LiveMap.PacketType.request
    case .response: L10n.Tools.Tools.LiveMap.PacketType.response
    case .groupData: L10n.Tools.Tools.LiveMap.PacketType.groupData
    case .anonRequest: L10n.Tools.Tools.LiveMap.PacketType.anonRequest
    case .path: L10n.Tools.Tools.LiveMap.PacketType.path
    case .multipart: L10n.Tools.Tools.LiveMap.PacketType.multipart
    case .control: L10n.Tools.Tools.LiveMap.PacketType.control
    case .rawCustom: L10n.Tools.Tools.LiveMap.PacketType.rawCustom
    case .unknown: L10n.Tools.Tools.LiveMap.PacketType.unknown
    }
  }
}
