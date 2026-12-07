import Foundation

// swiftformat:disable redundantRawValues
public enum QuickReplyToken: String, Codable, Sendable, CaseIterable, Hashable {
  // swiftlint:disable redundant_string_enum_value
  case path = "path"
  case sender = "sender"
  case hops = "hops"
  case snr = "snr"
  case rssi = "rssi"
  case lastHop = "lastHop"
  case lastHopName = "lastHopName"
  case firstHop = "firstHop"
  case firstHopName = "firstHopName"
  case msgTime = "msgTime"
  case arrivals = "arrivals"
  case time = "time"
  case utc = "utc"
  case date = "date"
  case battery = "battery"
  case voltage = "voltage"
  case region = "region"
  case grid = "grid"
  case coords = "coords"
  case altitude = "altitude"
  // swiftlint:enable redundant_string_enum_value

  public var requiresPath: Bool {
    switch self {
    case .path, .hops, .lastHop, .lastHopName, .firstHop, .firstHopName: true
    case .sender, .snr, .rssi, .msgTime, .arrivals,
         .time, .utc, .date, .battery, .voltage, .region, .grid, .coords, .altitude: false
    }
  }

  public var requiresMessageContext: Bool {
    switch self {
    case .path, .sender, .hops, .snr, .rssi, .lastHop, .lastHopName, .firstHop, .firstHopName, .msgTime, .arrivals: true
    case .time, .utc, .date, .battery, .voltage, .region, .grid, .coords, .altitude: false
    }
  }

  public var requiresLocation: Bool {
    switch self {
    case .grid, .coords, .altitude: true
    case .path, .sender, .hops, .snr, .rssi, .lastHop, .lastHopName, .firstHop, .firstHopName, .msgTime, .arrivals,
         .time, .utc, .date, .battery, .voltage, .region: false
    }
  }

  public var requiresBattery: Bool {
    switch self {
    case .battery, .voltage: true
    case .path, .sender, .hops, .snr, .rssi, .lastHop, .lastHopName, .firstHop, .firstHopName, .msgTime, .arrivals,
         .time, .utc, .date, .region, .grid, .coords, .altitude: false
    }
  }

  public var usesCurrentTime: Bool {
    switch self {
    case .time, .utc, .date: true
    case .path, .sender, .hops, .snr, .rssi, .lastHop, .lastHopName, .firstHop, .firstHopName, .msgTime, .arrivals,
         .battery, .voltage, .region, .grid, .coords, .altitude: false
    }
  }

  public static func availableTokens(for kind: QuickReplyTemplateKind) -> [QuickReplyToken] {
    switch kind {
    case .quickMessage:
      [.time, .utc, .date, .battery, .voltage, .region, .grid, .coords, .altitude]
    case .messageReply:
      allCases
    }
  }

  public var placeholder: String {
    "{\(rawValue)}"
  }
}

// swiftformat:enable redundantRawValues
