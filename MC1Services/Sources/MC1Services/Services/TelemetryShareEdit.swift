import Foundation
import MeshCore

public enum TelemetryCategory: Sendable, Equatable, Hashable, CaseIterable {
  case base
  case location
  case environment

  public var flag: MeshCore.ContactFlags {
    switch self {
    case .base: .telemetryBase
    case .location: .telemetryLocation
    case .environment: .telemetryEnvironment
    }
  }
}

public enum TelemetryAudience: UInt8, Sendable, Equatable, Hashable, CaseIterable {
  case off = 0
  case contacts = 1
  case everyone = 2

  public init(mode: UInt8) {
    self = Self(rawValue: mode) ?? .off
  }
}

public extension TelemetryModes {
  func audience(for category: TelemetryCategory) -> TelemetryAudience {
    switch category {
    case .base: TelemetryAudience(mode: base)
    case .location: TelemetryAudience(mode: location)
    case .environment: TelemetryAudience(mode: environment)
    }
  }

  func updating(_ category: TelemetryCategory, to audience: TelemetryAudience) -> TelemetryModes {
    var copy = self
    switch category {
    case .base: copy.base = audience.rawValue
    case .location: copy.location = audience.rawValue
    case .environment: copy.environment = audience.rawValue
    }
    return copy
  }
}

public enum TelemetrySharingSummary: Sendable, Equatable {
  case unavailable
  case repliesOff
  case noAccess
  case allowed([TelemetryCategory])

  public static func summarize(flags: UInt8, modes: TelemetryModes?) -> TelemetrySharingSummary {
    guard let modes else { return .unavailable }
    let baseAudience = modes.audience(for: .base)
    guard baseAudience != .off else { return .repliesOff }
    if baseAudience == .contacts, (flags & ContactFlags.telemetryBase.rawValue) == 0 {
      return .noAccess
    }

    var categories: [TelemetryCategory] = [.base]
    let locationAudience = modes.audience(for: .location)
    if locationAudience == .everyone
      || (locationAudience == .contacts && (flags & ContactFlags.telemetryLocation.rawValue) != 0) {
      categories.append(.location)
    }
    let environmentAudience = modes.audience(for: .environment)
    if environmentAudience == .everyone
      || (environmentAudience == .contacts && (flags & ContactFlags.telemetryEnvironment.rawValue) != 0) {
      categories.append(.environment)
    }
    return .allowed(categories)
  }
}

public enum TelemetrySettingsSummary: Sendable, Equatable {
  case unavailable
  case off
  case audiences(everyone: [TelemetryCategory], contacts: [TelemetryCategory])

  public init(modes: TelemetryModes?) {
    guard let modes else {
      self = .unavailable
      return
    }
    let baseAudience = modes.audience(for: .base)
    guard baseAudience != .off else {
      self = .off
      return
    }
    if baseAudience == .contacts {
      var contacts: [TelemetryCategory] = [.base]
      if modes.audience(for: .location) != .off {
        contacts.append(.location)
      }
      if modes.audience(for: .environment) != .off {
        contacts.append(.environment)
      }
      self = .audiences(everyone: [], contacts: contacts)
      return
    }

    var everyone: [TelemetryCategory] = [.base]
    var contacts: [TelemetryCategory] = []
    switch modes.audience(for: .location) {
    case .off: break
    case .contacts: contacts.append(.location)
    case .everyone: everyone.append(.location)
    }
    switch modes.audience(for: .environment) {
    case .off: break
    case .contacts: contacts.append(.environment)
    case .everyone: everyone.append(.environment)
    }
    self = .audiences(everyone: everyone, contacts: contacts)
  }
}

public enum TelemetrySharingFooter: Sendable, Equatable {
  case unavailable
  case repliesOff
  case needsRequests(dependentCategories: [TelemetryCategory])
  case requestsStopsSharing([TelemetryCategory])
  case managedInTelemetrySettings

  public static func notes(flags: UInt8, modes: TelemetryModes?) -> [TelemetrySharingFooter] {
    guard let modes else { return [.unavailable] }
    let baseAudience = modes.audience(for: .base)
    if baseAudience == .off {
      return [.repliesOff]
    }
    let locationAudience = modes.audience(for: .location)
    let environmentAudience = modes.audience(for: .environment)
    let hasFixedCategory = baseAudience != .contacts
      || locationAudience != .contacts
      || environmentAudience != .contacts

    if baseAudience == .contacts, (flags & ContactFlags.telemetryBase.rawValue) == 0 {
      var dependent: [TelemetryCategory] = []
      if locationAudience == .contacts { dependent.append(.location) }
      if environmentAudience == .contacts { dependent.append(.environment) }
      var result: [TelemetrySharingFooter] = [.needsRequests(dependentCategories: dependent)]
      if hasFixedCategory {
        result.append(.managedInTelemetrySettings)
      }
      return result
    }

    var result: [TelemetrySharingFooter] = []
    if baseAudience == .contacts {
      var stopped: [TelemetryCategory] = []
      if locationAudience == .everyone
        || (locationAudience == .contacts && (flags & ContactFlags.telemetryLocation.rawValue) != 0) {
        stopped.append(.location)
      }
      if environmentAudience == .everyone
        || (environmentAudience == .contacts && (flags & ContactFlags.telemetryEnvironment.rawValue) != 0) {
        stopped.append(.environment)
      }
      if !stopped.isEmpty {
        result.append(.requestsStopsSharing(stopped))
      }
    }
    if hasFixedCategory {
      result.append(.managedInTelemetrySettings)
    }
    return result
  }
}

public enum TelemetryShareEdit {
  public static func flags(
    applying category: TelemetryCategory,
    granted: Bool,
    modes: TelemetryModes,
    to flags: UInt8
  ) -> UInt8 {
    let baseAudience = modes.audience(for: .base)
    if baseAudience == .contacts, category == .base, !granted {
      return flags & ~ContactFlags.telemetryAll.rawValue
    }
    if baseAudience == .contacts, category != .base, granted {
      return flags | category.flag.rawValue | ContactFlags.telemetryBase.rawValue
    }
    return granted ? (flags | category.flag.rawValue) : (flags & ~category.flag.rawValue)
  }

  public static func needsBaseGrant(flags: UInt8, modes: TelemetryModes) -> Bool {
    guard modes.audience(for: .base) == .contacts else { return false }
    guard (flags & ContactFlags.telemetryBase.rawValue) == 0 else { return false }
    let needsLocation = modes.audience(for: .location) == .contacts
      && (flags & ContactFlags.telemetryLocation.rawValue) != 0
    let needsEnvironment = modes.audience(for: .environment) == .contacts
      && (flags & ContactFlags.telemetryEnvironment.rawValue) != 0
    return needsLocation || needsEnvironment
  }
}
