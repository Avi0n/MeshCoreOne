import MC1Services
import SwiftUI

extension QuickReplyToken {
  var displayName: String {
    switch self {
    case .path: L10n.Settings.QuickReplies.Token.path
    case .sender: L10n.Settings.QuickReplies.Token.sender
    case .hops: L10n.Settings.QuickReplies.Token.hops
    case .snr: L10n.Settings.QuickReplies.Token.snr
    case .rssi: L10n.Settings.QuickReplies.Token.rssi
    case .lastHop: L10n.Settings.QuickReplies.Token.lastHop
    case .lastHopName: L10n.Settings.QuickReplies.Token.lastHopName
    case .firstHop: L10n.Settings.QuickReplies.Token.firstHop
    case .firstHopName: L10n.Settings.QuickReplies.Token.firstHopName
    case .msgTime: L10n.Settings.QuickReplies.Token.msgTime
    case .arrivals: L10n.Settings.QuickReplies.Token.arrivals
    case .time: L10n.Settings.QuickReplies.Token.time
    case .utc: L10n.Settings.QuickReplies.Token.utc
    case .date: L10n.Settings.QuickReplies.Token.date
    case .battery: L10n.Settings.QuickReplies.Token.battery
    case .voltage: L10n.Settings.QuickReplies.Token.voltage
    case .region: L10n.Settings.QuickReplies.Token.region
    case .grid: L10n.Settings.QuickReplies.Token.grid
    case .coords: L10n.Settings.QuickReplies.Token.coords
    case .altitude: L10n.Settings.QuickReplies.Token.altitude
    }
  }
}

enum QuickReplyDisplay {
  private static let sampleLatitude = 37.7749
  private static let sampleLongitude = -122.4194
  private static let sampleAltitudeMeters = 420.0
  private static let sampleSNR = 8.5
  private static let sampleRSSI = -94
  private static let sampleArrivalCount = 3
  private static let sampleBatteryPercent = 84
  private static let sampleBatteryVoltage = 4.05

  private static let sampleNow: Date = {
    var components = DateComponents()
    components.year = 2026
    components.month = 6
    components.day = 15
    components.hour = 14
    components.minute = 30
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(from: components) ?? Date(timeIntervalSince1970: 1_781_533_800)
  }()

  private static let sampleReceivedAt: Date = {
    var components = DateComponents()
    components.year = 2026
    components.month = 6
    components.day = 15
    components.hour = 14
    components.minute = 28
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(from: components) ?? Date(timeIntervalSince1970: 1_781_533_680)
  }()

  static func sampleContext(for kind: QuickReplyTemplateKind) -> QuickReplyContext {
    switch kind {
    case .messageReply:
      QuickReplyContext(
        senderName: "K7ABC",
        pathHops: ["2B", "2E", "8B", "A2"],
        isZeroHop: false,
        isPathUnavailable: false,
        snr: sampleSNR,
        hasMessageContext: true,
        rssi: sampleRSSI,
        messageReceivedAt: sampleReceivedAt,
        arrivalCount: sampleArrivalCount,
        firstHopName: "Ridge",
        lastHopName: "Summit",
        hasConnectedRadio: true,
        batteryPercent: sampleBatteryPercent,
        batteryVoltage: sampleBatteryVoltage,
        region: "#us-west",
        latitude: sampleLatitude,
        longitude: sampleLongitude,
        altitudeMeters: sampleAltitudeMeters,
        now: sampleNow
      )
    case .quickMessage:
      QuickReplyContext.standalone(
        hasConnectedRadio: true,
        batteryPercent: sampleBatteryPercent,
        batteryVoltage: sampleBatteryVoltage,
        region: "#us-west",
        latitude: sampleLatitude,
        longitude: sampleLongitude,
        altitudeMeters: sampleAltitudeMeters,
        now: sampleNow
      )
    }
  }

  static func tokenGroups(for kind: QuickReplyTemplateKind) -> [[QuickReplyToken]] {
    let timeGroup: [QuickReplyToken] = [.time, .utc, .date]
    let radioGroup: [QuickReplyToken] = [.battery, .voltage, .region]
    let locationGroup: [QuickReplyToken] = [.grid, .coords, .altitude]

    switch kind {
    case .quickMessage:
      return [timeGroup, radioGroup, locationGroup]
    case .messageReply:
      let messageGroup: [QuickReplyToken] = [
        .path, .sender, .hops, .snr, .rssi,
        .lastHop, .lastHopName, .firstHop, .firstHopName,
        .msgTime, .arrivals
      ]
      return [messageGroup, timeGroup, radioGroup, locationGroup]
    }
  }

  static func unavailableReasonText(
    for missingToken: QuickReplyToken?,
    hasConnectedRadio: Bool,
    isRequestingLocation: Bool
  ) -> String {
    switch missingToken {
    case .battery, .voltage:
      hasConnectedRadio
        ? L10n.Chats.Chats.QuickReply.Unavailable.battery
        : L10n.Chats.Chats.QuickReply.Unavailable.radioNotConnected
    case .region:
      hasConnectedRadio
        ? L10n.Chats.Chats.QuickReply.Unavailable.region
        : L10n.Chats.Chats.QuickReply.Unavailable.radioNotConnected
    case .grid, .coords:
      isRequestingLocation
        ? L10n.Chats.Chats.QuickReply.Unavailable.waitingForLocation
        : L10n.Chats.Chats.QuickReply.Unavailable.location
    case .altitude:
      isRequestingLocation
        ? L10n.Chats.Chats.QuickReply.Unavailable.waitingForLocation
        : L10n.Chats.Chats.QuickReply.Unavailable.altitude
    case .path, .sender, .hops, .snr, .rssi, .lastHop, .lastHopName, .firstHop, .firstHopName,
         .msgTime, .arrivals, .time, .utc, .date, nil:
      L10n.Chats.Chats.QuickReply.Unavailable.repliesOnly
    }
  }

  static func attributedTemplate(
    _ segments: [QuickReplySegment],
    tokenForeground: Color = .primary,
    tokenBackground: Color = Color(.secondarySystemFill)
  ) -> AttributedString {
    var result = AttributedString()
    for segment in segments {
      switch segment {
      case let .text(text):
        result.append(AttributedString(text))
      case let .token(token):
        var pill = AttributedString(" \(token.displayName) ")
        pill.foregroundColor = tokenForeground
        pill.backgroundColor = tokenBackground
        pill.font = .subheadline.weight(.semibold)
        result.append(pill)
      }
    }
    return result
  }
}
