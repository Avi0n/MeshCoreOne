import MC1Services

private enum TelemetryFormattingConstants {
  static let summarySeparator = " · "
}

extension TelemetryAudience {
  var localizedTitle: String {
    switch self {
    case .off: L10n.Settings.Telemetry.Audience.off
    case .contacts: L10n.Settings.Telemetry.Audience.contacts
    case .everyone: L10n.Settings.Telemetry.Audience.everyone
    }
  }
}

extension TelemetryCategory {
  var localizedHeader: String {
    switch self {
    case .base: L10n.Settings.Telemetry.Requests.header
    case .location: L10n.Settings.Telemetry.Location.header
    case .environment: L10n.Settings.Telemetry.Sensors.header
    }
  }

  var localizedCategoryNoun: String {
    switch self {
    case .base: L10n.Settings.Telemetry.Category.battery
    case .location: L10n.Settings.Telemetry.Category.location
    case .environment: L10n.Settings.Telemetry.Category.sensors
    }
  }

  static func settingsFooterLines(for modes: TelemetryModes) -> [String] {
    if modes.audience(for: .base) == .off {
      return [
        L10n.Settings.Telemetry.Requests.off,
        L10n.Settings.Telemetry.Settings.requestsRequired
      ]
    }
    return TelemetryCategory.allCases.compactMap { $0.settingsFooter(for: modes) }
  }

  func settingsFooter(for modes: TelemetryModes) -> String? {
    let baseAudience = modes.audience(for: .base)
    let audience = modes.audience(for: self)
    switch self {
    case .base:
      switch audience {
      case .off: return L10n.Settings.Telemetry.Requests.off
      case .contacts: return L10n.Settings.Telemetry.Requests.contacts
      case .everyone: return L10n.Settings.Telemetry.Requests.everyone
      }
    case .location:
      switch audience {
      case .off: return L10n.Settings.Telemetry.Location.off
      case .contacts:
        return baseAudience == .contacts
          ? L10n.Settings.Telemetry.Location.contactsLimited
          : L10n.Settings.Telemetry.Location.contacts
      case .everyone:
        return baseAudience == .contacts
          ? L10n.Settings.Telemetry.Location.everyoneLimited
          : L10n.Settings.Telemetry.Location.everyone
      }
    case .environment:
      switch audience {
      case .off: return nil
      case .contacts:
        return baseAudience == .contacts
          ? L10n.Settings.Telemetry.Sensors.contactsLimited
          : L10n.Settings.Telemetry.Sensors.contacts
      case .everyone:
        return baseAudience == .contacts
          ? L10n.Settings.Telemetry.Sensors.everyoneLimited
          : L10n.Settings.Telemetry.Sensors.everyone
      }
    }
  }
}

extension TelemetrySettingsSummary {
  var localizedText: String {
    switch self {
    case .unavailable:
      return L10n.Settings.Telemetry.Sharing.unavailable
    case .off:
      return L10n.Settings.Telemetry.Summary.off
    case let .audiences(everyone, contacts):
      var segments: [String] = []
      if !everyone.isEmpty {
        let list = everyone.map(\.localizedCategoryNoun).formatted(.list(type: .and))
        segments.append(L10n.Settings.Telemetry.Summary.forEveryone(list))
      }
      if !contacts.isEmpty {
        let list = contacts.map(\.localizedCategoryNoun).formatted(.list(type: .and))
        segments.append(L10n.Settings.Telemetry.Summary.forSelectedContacts(list))
      }
      return segments.joined(separator: TelemetryFormattingConstants.summarySeparator)
    }
  }
}

extension TelemetrySharingSummary {
  var localizedText: String {
    switch self {
    case .unavailable:
      L10n.Settings.Telemetry.Sharing.unavailable
    case .repliesOff:
      L10n.Settings.Telemetry.Sharing.repliesOff
    case .noAccess:
      L10n.Settings.Telemetry.Sharing.noAccess
    case let .allowed(categories):
      categories.map(\.localizedCategoryNoun).formatted(.list(type: .and))
    }
  }
}

extension TelemetrySharingFooter {
  var localizedText: String {
    switch self {
    case .unavailable:
      return L10n.Settings.Telemetry.Sharing.unavailableFooter
    case .repliesOff:
      return L10n.Settings.Telemetry.Sharing.repliesOffFooter
    case let .needsRequests(dependentCategories):
      if dependentCategories.isEmpty {
        return L10n.Settings.Telemetry.Sharing.needsRequests
      }
      let list = dependentCategories.map(\.localizedHeader).formatted(.list(type: .or))
      return L10n.Settings.Telemetry.Sharing.needsRequestsWithDependent(list)
    case let .requestsStopsSharing(categories):
      let list = categories.map(\.localizedHeader).formatted(.list(type: .and))
      return L10n.Settings.Telemetry.Sharing.requestsStopsSharing(list)
    case .managedInTelemetrySettings:
      return L10n.Settings.Telemetry.Sharing.managedInSettings
    }
  }
}
