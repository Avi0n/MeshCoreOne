import Foundation

public struct QuickReplyContext: Sendable, Equatable {
  public let hasMessageContext: Bool
  public let senderName: String?
  public let pathHops: [String]
  public let isZeroHop: Bool
  public let isPathUnavailable: Bool
  public let snr: Double?
  public let rssi: Int?
  public let messageReceivedAt: Date?
  public let arrivalCount: Int?
  public let firstHopName: String?
  public let lastHopName: String?
  public let hasConnectedRadio: Bool
  public let batteryPercent: Int?
  public let batteryVoltage: Double?
  public let region: String?
  public let latitude: Double?
  public let longitude: Double?
  public let altitudeMeters: Double?
  public let now: Date
  public let timeZone: TimeZone
  public let locale: Locale

  public init(
    senderName: String?,
    pathHops: [String],
    isZeroHop: Bool,
    isPathUnavailable: Bool,
    snr: Double?,
    hasMessageContext: Bool = true,
    rssi: Int? = nil,
    messageReceivedAt: Date? = nil,
    arrivalCount: Int? = nil,
    firstHopName: String? = nil,
    lastHopName: String? = nil,
    hasConnectedRadio: Bool = false,
    batteryPercent: Int? = nil,
    batteryVoltage: Double? = nil,
    region: String? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    altitudeMeters: Double? = nil,
    now: Date = Date(),
    timeZone: TimeZone = .current,
    locale: Locale = .current
  ) {
    self.hasMessageContext = hasMessageContext
    self.senderName = senderName
    self.pathHops = pathHops
    self.isZeroHop = isZeroHop
    self.isPathUnavailable = isPathUnavailable
    self.snr = snr
    self.rssi = rssi
    self.messageReceivedAt = messageReceivedAt
    self.arrivalCount = arrivalCount
    self.firstHopName = firstHopName
    self.lastHopName = lastHopName
    self.hasConnectedRadio = hasConnectedRadio
    self.batteryPercent = batteryPercent
    self.batteryVoltage = batteryVoltage
    self.region = region
    self.latitude = latitude
    self.longitude = longitude
    self.altitudeMeters = altitudeMeters
    self.now = now
    self.timeZone = timeZone
    self.locale = locale
  }

  /// Gates path availability on flood routing so direct-routed packets are never
  /// misclassified as 0-hop flood arrivals or formatted with unconsumed forward hops.
  public init(
    senderName: String?,
    isFloodRouted: Bool,
    pathHops: [String],
    isZeroHop: Bool,
    isPathUnavailable: Bool,
    snr: Double?,
    rssi: Int? = nil,
    messageReceivedAt: Date? = nil,
    arrivalCount: Int? = nil,
    firstHopName: String? = nil,
    lastHopName: String? = nil,
    hasConnectedRadio: Bool = false,
    batteryPercent: Int? = nil,
    batteryVoltage: Double? = nil,
    region: String? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    altitudeMeters: Double? = nil,
    now: Date = Date(),
    timeZone: TimeZone = .current,
    locale: Locale = .current
  ) {
    let pathAvailable = isFloodRouted && !isPathUnavailable
    let hasResolvedHops = pathAvailable && !isZeroHop
    hasMessageContext = true
    self.senderName = senderName
    self.pathHops = pathAvailable ? pathHops : []
    self.isZeroHop = pathAvailable && isZeroHop
    self.isPathUnavailable = !pathAvailable
    self.snr = snr
    self.rssi = rssi
    self.messageReceivedAt = messageReceivedAt
    self.arrivalCount = arrivalCount
    self.firstHopName = hasResolvedHops ? firstHopName : nil
    self.lastHopName = hasResolvedHops ? lastHopName : nil
    self.hasConnectedRadio = hasConnectedRadio
    self.batteryPercent = batteryPercent
    self.batteryVoltage = batteryVoltage
    self.region = region
    self.latitude = latitude
    self.longitude = longitude
    self.altitudeMeters = altitudeMeters
    self.now = now
    self.timeZone = timeZone
    self.locale = locale
  }

  public static func standalone(
    hasConnectedRadio: Bool = false,
    batteryPercent: Int? = nil,
    batteryVoltage: Double? = nil,
    region: String? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    altitudeMeters: Double? = nil,
    now: Date = Date(),
    timeZone: TimeZone = .current,
    locale: Locale = .current
  ) -> QuickReplyContext {
    QuickReplyContext(
      senderName: nil,
      pathHops: [],
      isZeroHop: false,
      isPathUnavailable: true,
      snr: nil,
      hasMessageContext: false,
      hasConnectedRadio: hasConnectedRadio,
      batteryPercent: batteryPercent,
      batteryVoltage: batteryVoltage,
      region: region,
      latitude: latitude,
      longitude: longitude,
      altitudeMeters: altitudeMeters,
      now: now,
      timeZone: timeZone,
      locale: locale
    )
  }
}
