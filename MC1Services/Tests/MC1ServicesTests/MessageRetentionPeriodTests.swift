import Foundation
@testable import MC1Services
import Testing

@Suite("MessageRetentionPeriod")
struct MessageRetentionPeriodTests {
  @Test
  func `Raw values and display order are pinned`() {
    #expect(MessageRetentionPeriod.oneDay.rawValue == 1)
    #expect(MessageRetentionPeriod.sevenDays.rawValue == 7)
    #expect(MessageRetentionPeriod.fourteenDays.rawValue == 14)
    #expect(MessageRetentionPeriod.thirtyDays.rawValue == 30)
    #expect(MessageRetentionPeriod.forever.rawValue == 0)

    #expect(MessageRetentionPeriod.displayOrder == [
      .oneDay, .sevenDays, .fourteenDays, .thirtyDays, .forever,
    ])
    #expect(MessageRetentionPeriod(storedRawValue: 999) == .forever)
    #expect(MessageRetentionPeriod(storedRawValue: -1) == .forever)
    #expect(AppStorageKey.defaultMessageRetentionDays == 0)
  }

  @Test
  func `Rolling cutoff dates subtract exact 86400s days`() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    #expect(MessageRetentionPeriod.forever.days == nil)
    #expect(MessageRetentionPeriod.forever.cutoffDate(relativeTo: now) == nil)
    #expect(MessageRetentionPeriod.oneDay.cutoffDate(relativeTo: now) == now.addingTimeInterval(-86400))
    #expect(MessageRetentionPeriod.sevenDays.cutoffDate(relativeTo: now) == now.addingTimeInterval(-7 * 86400))
    #expect(MessageRetentionPeriod.fourteenDays.cutoffDate(relativeTo: now) == now.addingTimeInterval(-14 * 86400))
    #expect(MessageRetentionPeriod.thirtyDays.cutoffDate(relativeTo: now) == now.addingTimeInterval(-30 * 86400))
  }

  @Test
  func `isShorter covers all 25 retention pairs`() {
    let all = MessageRetentionPeriod.displayOrder
    for candidate in all {
      for current in all {
        let expected: Bool = switch (candidate, current) {
        case (.forever, _):
          false
        case (_, .forever):
          true
        default:
          candidate.rawValue < current.rawValue
        }
        #expect(candidate.isShorter(than: current) == expected)
      }
    }
  }
}
