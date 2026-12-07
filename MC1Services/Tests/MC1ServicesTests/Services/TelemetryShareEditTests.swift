import Foundation
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("Telemetry share edit rules")
struct TelemetryShareEditTests {
  private static let preservedMask: UInt8 = ContactFlags.favorite.rawValue | ContactFlags.remoteCLIAllowed.rawValue

  struct FlagsCase: Sendable {
    let category: TelemetryCategory
    let granted: Bool
    let baseMode: UInt8
    let startFlags: UInt8
    let expectedFlags: UInt8
  }

  private static let flagsCases: [FlagsCase] = [
    FlagsCase(category: .base, granted: true, baseMode: 1, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x06),
    FlagsCase(category: .base, granted: false, baseMode: 1, startFlags: 0x11 | 0x0E, expectedFlags: 0x11),
    FlagsCase(category: .location, granted: true, baseMode: 1, startFlags: 0x11 | 0x08, expectedFlags: 0x11 | 0x0E),
    FlagsCase(category: .location, granted: false, baseMode: 1, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x0A),
    FlagsCase(category: .environment, granted: true, baseMode: 1, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x0E),
    FlagsCase(category: .environment, granted: false, baseMode: 1, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x06),
    FlagsCase(category: .base, granted: true, baseMode: 0, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x06),
    FlagsCase(category: .base, granted: false, baseMode: 0, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .location, granted: true, baseMode: 0, startFlags: 0x11 | 0x08, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .location, granted: false, baseMode: 0, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x0A),
    FlagsCase(category: .environment, granted: true, baseMode: 0, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .environment, granted: false, baseMode: 0, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x06),
    FlagsCase(category: .base, granted: true, baseMode: 2, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x06),
    FlagsCase(category: .base, granted: false, baseMode: 2, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .location, granted: true, baseMode: 2, startFlags: 0x11 | 0x08, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .location, granted: false, baseMode: 2, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x0A),
    FlagsCase(category: .environment, granted: true, baseMode: 2, startFlags: 0x11 | 0x04, expectedFlags: 0x11 | 0x0C),
    FlagsCase(category: .environment, granted: false, baseMode: 2, startFlags: 0x11 | 0x0E, expectedFlags: 0x11 | 0x06)
  ]

  @Test(arguments: flagsCases)
  func `flags applying updates only expected telemetry bits`(item: FlagsCase) {
    let modes = TelemetryModes(base: item.baseMode, location: 1, environment: 1)
    let result = TelemetryShareEdit.flags(
      applying: item.category,
      granted: item.granted,
      modes: modes,
      to: item.startFlags
    )
    #expect(result == item.expectedFlags)
    #expect((result & Self.preservedMask) == (item.startFlags & Self.preservedMask))
  }

  struct BaseGrantCase: Sendable {
    let flags: UInt8
    let modes: TelemetryModes
    let expected: Bool
  }

  private static let baseGrantCases: [BaseGrantCase] = [
    BaseGrantCase(flags: 0x00, modes: TelemetryModes(base: 1, location: 1, environment: 1), expected: false),
    BaseGrantCase(flags: 0x02, modes: TelemetryModes(base: 1, location: 1, environment: 1), expected: false),
    BaseGrantCase(flags: 0x06, modes: TelemetryModes(base: 1, location: 1, environment: 1), expected: false),
    BaseGrantCase(flags: 0x04, modes: TelemetryModes(base: 1, location: 0, environment: 0), expected: false),
    BaseGrantCase(flags: 0x04, modes: TelemetryModes(base: 1, location: 2, environment: 0), expected: false),
    BaseGrantCase(flags: 0x04, modes: TelemetryModes(base: 1, location: 1, environment: 0), expected: true),
    BaseGrantCase(flags: 0x08, modes: TelemetryModes(base: 1, location: 0, environment: 0), expected: false),
    BaseGrantCase(flags: 0x08, modes: TelemetryModes(base: 1, location: 0, environment: 2), expected: false),
    BaseGrantCase(flags: 0x08, modes: TelemetryModes(base: 1, location: 0, environment: 1), expected: true),
    BaseGrantCase(flags: 0x04, modes: TelemetryModes(base: 0, location: 1, environment: 1), expected: false),
    BaseGrantCase(flags: 0x04, modes: TelemetryModes(base: 2, location: 1, environment: 1), expected: false)
  ]

  @Test(arguments: baseGrantCases)
  func `needsBaseGrant matches base Contacts and orphan Contacts bits`(item: BaseGrantCase) {
    #expect(TelemetryShareEdit.needsBaseGrant(flags: item.flags, modes: item.modes) == item.expected)
  }

  struct SummaryCase: Sendable {
    let flags: UInt8
    let modes: TelemetryModes?
    let sharingSummary: TelemetrySharingSummary
    let settingsSummary: TelemetrySettingsSummary
    let footer: [TelemetrySharingFooter]
  }

  private static let summaryCases: [SummaryCase] = [
    SummaryCase(
      flags: 0x0E,
      modes: nil,
      sharingSummary: .unavailable,
      settingsSummary: .unavailable,
      footer: [.unavailable]
    ),
    SummaryCase(
      flags: 0x0E,
      modes: TelemetryModes(base: 3, location: 2, environment: 2),
      sharingSummary: .repliesOff,
      settingsSummary: .off,
      footer: [.repliesOff]
    ),
    SummaryCase(
      flags: 0x0E,
      modes: TelemetryModes(base: 0, location: 1, environment: 2),
      sharingSummary: .repliesOff,
      settingsSummary: .off,
      footer: [.repliesOff]
    ),
    SummaryCase(
      flags: 0x00,
      modes: TelemetryModes(base: 2, location: 0, environment: 0),
      sharingSummary: .allowed([.base]),
      settingsSummary: .audiences(everyone: [.base], contacts: []),
      footer: [.managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x00,
      modes: TelemetryModes(base: 2, location: 1, environment: 0),
      sharingSummary: .allowed([.base]),
      settingsSummary: .audiences(everyone: [.base], contacts: [.location]),
      footer: [.managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x04,
      modes: TelemetryModes(base: 2, location: 1, environment: 0),
      sharingSummary: .allowed([.base, .location]),
      settingsSummary: .audiences(everyone: [.base], contacts: [.location]),
      footer: [.managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x00,
      modes: TelemetryModes(base: 1, location: 0, environment: 0),
      sharingSummary: .noAccess,
      settingsSummary: .audiences(everyone: [], contacts: [.base]),
      footer: [.needsRequests(dependentCategories: []), .managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x02,
      modes: TelemetryModes(base: 1, location: 0, environment: 0),
      sharingSummary: .allowed([.base]),
      settingsSummary: .audiences(everyone: [], contacts: [.base]),
      footer: [.managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x04,
      modes: TelemetryModes(base: 1, location: 1, environment: 0),
      sharingSummary: .noAccess,
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location]),
      footer: [.needsRequests(dependentCategories: [.location]), .managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x00,
      modes: TelemetryModes(base: 1, location: 1, environment: 1),
      sharingSummary: .noAccess,
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location, .environment]),
      footer: [.needsRequests(dependentCategories: [.location, .environment])]
    ),
    SummaryCase(
      flags: 0x02,
      modes: TelemetryModes(base: 1, location: 1, environment: 1),
      sharingSummary: .allowed([.base]),
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location, .environment]),
      footer: []
    ),
    SummaryCase(
      flags: 0x06,
      modes: TelemetryModes(base: 1, location: 1, environment: 1),
      sharingSummary: .allowed([.base, .location]),
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location, .environment]),
      footer: [.requestsStopsSharing([.location])]
    ),
    SummaryCase(
      flags: 0x02,
      modes: TelemetryModes(base: 1, location: 2, environment: 0),
      sharingSummary: .allowed([.base, .location]),
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location]),
      footer: [.requestsStopsSharing([.location]), .managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x00,
      modes: TelemetryModes(base: 1, location: 2, environment: 0),
      sharingSummary: .noAccess,
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location]),
      footer: [.needsRequests(dependentCategories: []), .managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x0E,
      modes: TelemetryModes(base: 1, location: 1, environment: 2),
      sharingSummary: .allowed([.base, .location, .environment]),
      settingsSummary: .audiences(everyone: [], contacts: [.base, .location, .environment]),
      footer: [.requestsStopsSharing([.location, .environment]), .managedInTelemetrySettings]
    ),
    SummaryCase(
      flags: 0x0A,
      modes: TelemetryModes(base: 2, location: 2, environment: 1),
      sharingSummary: .allowed([.base, .location, .environment]),
      settingsSummary: .audiences(everyone: [.base, .location], contacts: [.environment]),
      footer: [.managedInTelemetrySettings]
    )
  ]

  @Test(arguments: summaryCases)
  func `summaries and footer follow firmware audience rules`(item: SummaryCase) {
    #expect(TelemetrySharingSummary.summarize(flags: item.flags, modes: item.modes) == item.sharingSummary)
    #expect(TelemetrySettingsSummary(modes: item.modes) == item.settingsSummary)
    #expect(TelemetrySharingFooter.notes(flags: item.flags, modes: item.modes) == item.footer)
  }
}
