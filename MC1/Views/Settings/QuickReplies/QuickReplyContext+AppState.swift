import CoreLocation
import MC1Services

extension QuickReplyContext {
  @MainActor
  static func makeStandalone(
    appState: AppState,
    effectiveRegionName: String?,
    requiredTokens: Set<QuickReplyToken>,
    now: Date = Date()
  ) -> QuickReplyContext {
    let radioSnapshot = connectedRadioSnapshot(
      appState: appState,
      requiredTokens: requiredTokens
    )
    let locationSnapshot = resolveLocationSnapshot(
      appState: appState,
      requiredTokens: requiredTokens
    )
    let region: String? = requiredTokens.contains(.region)
      ? trimmedNonEmpty(effectiveRegionName)
      : nil

    return QuickReplyContext.standalone(
      hasConnectedRadio: radioSnapshot.hasConnectedRadio,
      batteryPercent: radioSnapshot.batteryPercent,
      batteryVoltage: radioSnapshot.batteryVoltage,
      region: region,
      latitude: locationSnapshot.latitude,
      longitude: locationSnapshot.longitude,
      altitudeMeters: locationSnapshot.altitudeMeters,
      now: now
    )
  }

  @MainActor
  static func makeReply(
    message: MessageDTO,
    activeArrival: MessagePathArrival?,
    arrivalCount: Int,
    wireSenderName: String?,
    activeRegionName: String?,
    firstHopName: String?,
    lastHopName: String?,
    appState: AppState,
    requiredTokens: Set<QuickReplyToken>,
    now: Date = Date()
  ) -> QuickReplyContext {
    let radioSnapshot = connectedRadioSnapshot(
      appState: appState,
      requiredTokens: requiredTokens
    )
    let locationSnapshot = resolveLocationSnapshot(
      appState: appState,
      requiredTokens: requiredTokens
    )
    let messageRegion = RegionScopeSemantics.chipLabel(
      from: RegionScopeSemantics.coalesce(
        scope: message.regionScope,
        matches: message.regionScopeMatches
      )
    )
    let region = messageRegion ?? trimmedNonEmpty(activeRegionName)
    let pathAvailable = message.isFloodRouted
      && activeArrival != nil
      && !(activeArrival?.isPathUnavailable ?? true)

    return QuickReplyContext(
      senderName: wireSenderName ?? (message.isChannelMessage ? message.senderNodeName : nil),
      isFloodRouted: message.isFloodRouted,
      pathHops: pathAvailable ? (activeArrival?.pathHops.map(\.hex) ?? []) : [],
      isZeroHop: pathAvailable && (activeArrival?.isZeroHop == true),
      isPathUnavailable: !pathAvailable,
      snr: activeArrival?.snr ?? message.snr,
      rssi: activeArrival?.rssi ?? message.rssi,
      messageReceivedAt: activeArrival?.receivedAt ?? message.date,
      arrivalCount: arrivalCount > 0 ? arrivalCount : nil,
      firstHopName: firstHopName,
      lastHopName: lastHopName,
      hasConnectedRadio: radioSnapshot.hasConnectedRadio,
      batteryPercent: radioSnapshot.batteryPercent,
      batteryVoltage: radioSnapshot.batteryVoltage,
      region: region,
      latitude: locationSnapshot.latitude,
      longitude: locationSnapshot.longitude,
      altitudeMeters: locationSnapshot.altitudeMeters,
      now: now
    )
  }

  private struct ConnectedRadioSnapshot {
    let hasConnectedRadio: Bool
    let batteryPercent: Int?
    let batteryVoltage: Double?
  }

  private struct LocationSnapshot {
    let latitude: Double?
    let longitude: Double?
    let altitudeMeters: Double?
  }

  @MainActor
  private static func connectedRadioSnapshot(
    appState: AppState,
    requiredTokens: Set<QuickReplyToken>
  ) -> ConnectedRadioSnapshot {
    let device = appState.connectionState.isConnected ? appState.connectedDevice : nil
    let isConnected = device != nil
    let needsBattery = requiredTokens.contains(.battery) || requiredTokens.contains(.voltage)

    var batteryPercent: Int?
    var batteryVoltage: Double?
    if needsBattery,
       let device,
       let battery = appState.batteryMonitor.deviceBattery,
       battery.isBatteryPresent {
      batteryPercent = battery.percentage(using: appState.batteryMonitor.activeBatteryOCVArray(for: device))
      batteryVoltage = battery.voltage
    }

    return ConnectedRadioSnapshot(
      hasConnectedRadio: isConnected,
      batteryPercent: batteryPercent,
      batteryVoltage: batteryVoltage
    )
  }

  @MainActor
  private static func resolveLocationSnapshot(
    appState: AppState,
    requiredTokens: Set<QuickReplyToken>
  ) -> LocationSnapshot {
    let needsCoordinate = requiredTokens.contains(.grid) || requiredTokens.contains(.coords)
    let needsAltitude = requiredTokens.contains(.altitude)
    guard needsCoordinate || needsAltitude else {
      return LocationSnapshot(latitude: nil, longitude: nil, altitudeMeters: nil)
    }

    let locationService = appState.locationService
    let validPhoneLocation: CLLocation? = if locationService.isAuthorized,
                                             let loc = locationService.currentLocation,
                                             loc.horizontalAccuracy >= 0,
                                             CLLocationCoordinate2DIsValid(loc.coordinate) {
      loc
    } else {
      nil
    }

    var latitude: Double?
    var longitude: Double?
    if needsCoordinate {
      if let coordinate = validPhoneLocation?.coordinate {
        latitude = coordinate.latitude
        longitude = coordinate.longitude
      } else if let device = appState.connectedDevice, device.hasLocation {
        latitude = device.latitude
        longitude = device.longitude
      }
    }

    let altitudeMeters: Double? = if needsAltitude,
                                     let validPhoneLocation,
                                     validPhoneLocation.verticalAccuracy >= 0,
                                     validPhoneLocation.altitude.isFinite {
      validPhoneLocation.altitude
    } else {
      nil
    }

    return LocationSnapshot(
      latitude: latitude,
      longitude: longitude,
      altitudeMeters: altitudeMeters
    )
  }

  private static func trimmedNonEmpty(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}
