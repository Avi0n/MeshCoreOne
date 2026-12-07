import Foundation
import MC1Services

extension MessageRetentionPeriod {
  var localizedLabel: String {
    switch self {
    case .forever:
      L10n.Settings.Settings.MessageHistory.forever
    case .oneDay, .sevenDays, .fourteenDays, .thirtyDays:
      L10n.Settings.Settings.MessageHistory.days(rawValue)
    }
  }

  var localizedDuration: String {
    switch self {
    case .forever:
      L10n.Settings.Settings.MessageHistory.forever
    case .oneDay, .sevenDays, .fourteenDays, .thirtyDays:
      L10n.Settings.Settings.MessageHistory.daysLowercase(rawValue)
    }
  }
}
