import MC1Services
import SwiftUI
import UIKit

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

  private var liveMapColorName: String {
    switch self {
    case .advert: "LiveMap/Advert"
    case .groupText: "LiveMap/GroupText"
    case .textMessage: "LiveMap/DirectMessage"
    case .trace: "LiveMap/Trace"
    case .ack: "LiveMap/Ack"
    case .request: "LiveMap/Request"
    case .response: "LiveMap/Response"
    case .groupData: "LiveMap/GroupData"
    case .anonRequest: "LiveMap/AnonRequest"
    case .path: "LiveMap/Path"
    case .multipart: "LiveMap/Multipart"
    case .control: "LiveMap/Control"
    case .rawCustom: "LiveMap/RawCustom"
    case .unknown: "LiveMap/Unknown"
    }
  }

  var liveMapColor: Color {
    Color(liveMapColorName)
  }

  private static let fallbackCSSColor = "rgb(142, 142, 147)"

  func liveMapCSSColor(isDarkMode: Bool, highContrast: Bool) -> String {
    let traits = UITraitCollection { mutableTraits in
      mutableTraits.userInterfaceStyle = isDarkMode ? .dark : .light
      mutableTraits.accessibilityContrast = highContrast ? .high : .normal
    }
    guard let uiColor = UIColor(named: liveMapColorName, in: .main, compatibleWith: traits) else {
      return Self.fallbackCSSColor
    }
    let resolved = uiColor.resolvedColor(with: traits)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
      return Self.fallbackCSSColor
    }
    let r = min(255, max(0, Int((red * 255).rounded())))
    let g = min(255, max(0, Int((green * 255).rounded())))
    let b = min(255, max(0, Int((blue * 255).rounded())))
    return "rgb(\(r), \(g), \(b))"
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
