import MC1Services
import SwiftUI

extension PayloadType {
  /// Display order in the Live Map filter menu: common traffic first, specialized types below.
  static let liveMapFilterOrder: [PayloadType] = [
    .advert,
    .groupText,
    .textMessage,
    .trace,
    .ack,
    .request,
    .response,
    .groupData,
    .anonRequest,
    .path,
    .multipart,
    .control,
    .rawCustom,
    .unknown,
  ]

  var liveMapColor: Color {
    switch self {
    case .advert: Color("LiveMap/Advert")
    case .groupText: Color("LiveMap/GroupText")
    case .textMessage: Color("LiveMap/DirectMessage")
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

  /// Filled SF Symbol variants used inside Live Map's solid color tiles and filter menu.
  var liveMapSystemImage: String {
    switch self {
    case .advert: "dot.radiowaves.left.and.right"
    case .groupText: "bubble.left.and.bubble.right.fill"
    case .textMessage: "bubble.left.fill"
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
  var liveMapName: String {
    switch self {
    case .advert: L10n.Tools.Tools.LiveMap.PacketType.advert
    case .groupText: L10n.Tools.Tools.LiveMap.PacketType.groupText
    case .textMessage: L10n.Tools.Tools.LiveMap.PacketType.directMessage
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
