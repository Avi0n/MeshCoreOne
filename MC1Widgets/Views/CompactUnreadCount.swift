import SwiftUI

/// Unread content for the compact regions and the single minimal circle.
struct CompactUnreadCount: View {
  enum Presentation {
    case compact
    /// The unread symbol is in the leading region, leaving this region for digits.
    case limitedCompact
    case minimal
  }

  let count: Int
  let presentation: Presentation

  var body: some View {
    content
      .foregroundStyle(.primary)
      .contentTransition(.identity)
      .animation(nil, value: count)
      .transition(.identity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("\(count) unread messages"))
  }

  @ViewBuilder
  private var content: some View {
    switch presentation {
    case .compact:
      HStack(spacing: 2) {
        unreadSymbol
          .imageScale(.small)
        number
      }
    case .limitedCompact:
      number
        .font(.system(size: 13, weight: .semibold))
    case .minimal:
      VStack(spacing: 0) {
        unreadSymbol
          .font(.system(size: 9))
        number
          .font(.system(size: 11, weight: .semibold))
      }
    }
  }

  private var unreadSymbol: some View {
    Image(systemName: "envelope.badge")
      .foregroundStyle(.green)
      .accessibilityHidden(true)
  }

  private var number: some View {
    Text(count, format: .number.grouping(.never))
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.7)
  }
}
