import MC1Services
import SwiftUI
import UIKit

/// SF Symbol shown beside the send time when the sender's clock was invalid and the
/// app substituted a corrected value, signalling that the displayed time was adjusted.
private let correctedClockBadgeSymbol = "clock.badge.exclamationmark"
private let incomingHeardCountSymbol = "ear"
private let outgoingHeardRepeatsSymbol = "repeat"

/// Renders the in-bubble footer from a `MessageFooter`: send time, then the
/// incoming network slots (hop / path / region) or the outgoing status slots
/// (repeat count + delivery-status icon). Segments are joined with " • "
/// separators at standard dynamic type sizes and stacked vertically at
/// accessibility sizes. Each segment carries its own `.accessibilityLabel(...)`;
/// the container uses `.accessibilityElement(children: .combine)` so VoiceOver
/// surfaces the row as a single rotor stop.
struct BubbleFooterRow: View {
  let footer: MessageFooter
  let dynamicTypeSize: DynamicTypeSize
  /// Color for the send-time text. Varies by bubble: `.secondary` on the gray
  /// incoming bubble, a translucent outgoing-text color on the accent-colored
  /// outgoing bubble where `.secondary` would wash out. Hop/path/region rows
  /// stay `.secondary` because they only ever appear on incoming bubbles.
  var timeColor: Color = .secondary
  /// Retry callback for the failed-status icon; only outgoing bubbles pass one.
  var onRetry: (() -> Void)?

  var body: some View {
    let segments = footerSegments
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(segments.indices, id: \.self) { segments[$0] }
        }
      } else {
        HStack(spacing: 4) {
          ForEach(segments.indices, id: \.self) { index in
            segments[index]
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

  /// Canonical segment order is status → time → badges. Incoming bubbles hug the
  /// leading edge, so they render that order left-to-right. Outgoing bubbles hug
  /// the trailing edge, so the order is reversed to read right-to-left and stay
  /// anchored against the bubble's inner edge. Accessibility sizes stack the
  /// canonical order vertically regardless.
  private var footerSegments: [AnyView] {
    var status: [AnyView] = []
    var time: [AnyView] = []
    var badges: [AnyView] = []

    if footer.showStatusRow {
      status.append(AnyView(BubbleStatusFooter(footer: footer, color: timeColor, onRetry: onRetry)))
    }

    if let sendTime = footer.sendTimeToShow {
      time.append(AnyView(BubbleSendTimeFooter(
        date: sendTime,
        wasCorrected: footer.sendTimeWasCorrected,
        color: timeColor
      )))
    }

    if footer.corescopeState != .none, footer.showStatusRow {
      badges.append(AnyView(BubbleCorescopeFooter(
        state: footer.corescopeState, heard: footer.corescopeHeard, color: timeColor
      )))
    }
    if footer.heardRepeats > 0, footer.showStatusRow || footer.showHeardCount {
      let repeatCount = footer.showStatusRow
        ? footer.heardRepeats
        : 1 + footer.heardRepeats
      badges.append(AnyView(BubbleRepeatFooter(
        count: repeatCount,
        color: footer.showStatusRow ? timeColor : .secondary,
        usesHeardTimesAccessibility: !footer.showStatusRow
      )))
    }
    if footer.sendCount > 1, footer.showStatusRow {
      badges.append(AnyView(BubbleSendCountFooter(count: footer.sendCount, color: timeColor)))
    }
    if footer.showHop {
      badges.append(AnyView(BubbleHopCountFooter(hopCount: footer.hopCount)))
    }
    if let formattedPath = footer.formattedPath {
      badges.append(AnyView(BubblePathFooter(formattedPath: formattedPath)))
    }
    if let region = footer.regionToShow {
      badges.append(AnyView(BubbleRegionFooter(
        regionName: region,
        matchNames: footer.regionMatchNames,
        allowsWrap: dynamicTypeSize.isAccessibilitySize
      )))
    }

    let segments = status + time + badges
    // reverse for outgoing messages for proper RTL alignment
    return footer.showStatusRow && !dynamicTypeSize.isAccessibilitySize
      ? segments.reversed()
      : segments
  }
}

private struct BubbleSendTimeFooter: View {
  let date: Date
  let wasCorrected: Bool
  let color: Color

  private var timeText: String {
    date.formatted(date: .omitted, time: .shortened)
  }

  private var accessibilityLabel: String {
    wasCorrected
      ? L10n.Chats.Chats.Message.SendTime.correctedAccessibilityLabel(timeText)
      : L10n.Chats.Chats.Message.SendTime.accessibilityLabel(timeText)
  }

  var body: some View {
    HStack(spacing: 2) {
      if wasCorrected {
        Image(systemName: correctedClockBadgeSymbol)
      }
      Text(timeText)
    }
    .font(.caption2)
    .foregroundStyle(color)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityLabel)
  }
}

/// Rounded capsule chip shared by the hop / path / region / repeat footer
/// slots: compact interior padding with a hairline capsule border.
private extension View {
  func footerChip(color: Color) -> some View {
    padding(.horizontal, 6)
      .padding(.vertical, 2)
      .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
  }
}

private struct BubbleHopCountFooter: View {
  let hopCount: Int

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "arrowshape.bounce.right")
      Text("\(hopCount)")
    }
    .font(.caption2)
    .foregroundStyle(.secondary)
    .footerChip(color: .secondary)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(L10n.Chats.Chats.Message.HopCount.accessibilityLabel(hopCount))
  }
}

/// Path chip that shows the hop IDs on a single line. `MessagePathFormatter` already middle-truncated
/// the string to four nodes, so this renders it verbatim — no width-measuring `ViewThatFits`, which
/// had hitched the per-cell layout during scroll. The accessibility label reads the same string, so
/// VoiceOver matches what's on screen.
private struct BubblePathFooter: View {
  let formattedPath: String

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
      Text(formattedPath).lineLimit(1)
    }
    .font(.caption2.monospaced())
    .foregroundStyle(.secondary)
    .footerChip(color: .secondary)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(L10n.Chats.Chats.Message.Path.accessibilityLabel(formattedPath))
  }
}

private struct BubbleRegionFooter: View {
  let regionName: String
  let matchNames: [String]
  let allowsWrap: Bool

  private var isAmbiguous: Bool {
    matchNames.count > 1
  }

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "globe")
      Text(regionName)
        .lineLimit(allowsWrap ? nil : 1)
      if isAmbiguous {
        // Explicit region L10n only; do not use path-hop default strings.
        let listBody = "\n" + matchNames.joined(separator: "\n")
        FallbackMatchIndicatorView(
          accessibilityLabel: L10n.Chats.Chats.Message.Region.Ambiguous.possibleMatch,
          accessibilityHint: L10n.Chats.Chats.Message.Region.Ambiguous.possibleMatchHint,
          title: L10n.Chats.Chats.Message.Region.Ambiguous.popoverTitle,
          explanation: L10n.Chats.Chats.Message.Region.Ambiguous.popoverBody(listBody)
        )
      }
    }
    .font(.caption2)
    .foregroundStyle(.secondary)
    .footerChip(color: .secondary)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(MessageRegionAccessibility.label(regionName: regionName, matchNames: matchNames))
  }
}

/// Shared VoiceOver label for the region chip and the whole-bubble combined label.
enum MessageRegionAccessibility {
  static func label(regionName: String, matchNames: [String]) -> String {
    if matchNames.count > 1 {
      let list = ListFormatter.localizedString(byJoining: matchNames)
      return L10n.Chats.Chats.Message.Region.ambiguousAccessibilityLabel(list)
    }
    return L10n.Chats.Chats.Message.Region.accessibilityLabel(regionName)
  }
}

/// Whether a CoreScope observer picked this channel message up: globe + count when seen,
/// spinner-ish while checking, slashed globe when not seen, wifi-slash when CoreScope is unreachable.
private struct BubbleCorescopeFooter: View {
  let state: CorescopeState
  let heard: Int
  let color: Color

  private var symbol: String {
    switch state {
    case .none, .checking: "globe"
    case .seen: "globe"
    case .notSeen: "exclamationmark.triangle"
    case .offline: "wifi.slash"
    }
  }

  private var accessibilityLabel: String {
    switch state {
    case .none, .checking: L10n.Chats.Chats.Message.Corescope.checking
    case .seen: L10n.Chats.Chats.Message.Corescope.seen(heard)
    case .notSeen: L10n.Chats.Chats.Message.Corescope.notSeen
    case .offline: L10n.Chats.Chats.Message.Corescope.offline
    }
  }

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: symbol)
      switch state {
      case .seen: Text("\(heard)")
      case .checking, .none: Text("…")
      case .notSeen, .offline: EmptyView()
      }
    }
    .font(.caption2)
    .foregroundStyle(color)
    .opacity(state == .checking ? 0.6 : 1)
    .footerChip(color: color)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityLabel)
  }
}

/// How many times this message was heard over the mesh: ear on incoming flood
/// copies, repeat on outgoing heard-repeats, plus the count.
private struct BubbleRepeatFooter: View {
  let count: Int
  let color: Color
  var usesHeardTimesAccessibility: Bool = false

  private var symbolName: String {
    usesHeardTimesAccessibility ? incomingHeardCountSymbol : outgoingHeardRepeatsSymbol
  }

  private var accessibilityLabel: String {
    if usesHeardTimesAccessibility {
      return count == 1
        ? L10n.Chats.Chats.Message.Action.HeardTimes.singular
        : L10n.Chats.Chats.Message.Action.HeardTimes.plural(count)
    }
    let word = count == 1
      ? L10n.Chats.Chats.Message.Repeat.singular
      : L10n.Chats.Chats.Message.Repeat.plural
    return "\(count) \(word)"
  }

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: symbolName)
      Text("\(count)")
    }
    .font(.caption2)
    .foregroundStyle(color)
    .footerChip(color: color)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityLabel)
  }
}

/// Number of times an outgoing message was (re)sent over the mesh, shown as a
/// `2x`-style multiplier badge. Only appears once the send count exceeds one.
private struct BubbleSendCountFooter: View {
  let count: Int
  let color: Color

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "paperplane")
      Text("\(count)x")
    }
    .font(.caption2)
    .foregroundStyle(color)
    .footerChip(color: color)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(L10n.Chats.Chats.Message.Status.sentMultiple(count))
  }
}

/// Outgoing delivery-status icon shown trailing inside the bubble. A spinner
/// while in flight (with an `n/N` attempt count while retrying), a dotted check
/// for a queued channel broadcast, a filled check once delivered, and a tappable
/// retry glyph on failure.
private struct BubbleStatusFooter: View {
  let footer: MessageFooter
  let color: Color
  let onRetry: (() -> Void)?

  @State private var retryInvocationCounter: Int = 0

  var body: some View {
    Group {
      switch footer.status {
      case .pending, .sending:
        spinner
      case .retrying:
        HStack(spacing: 3) {
          spinner
          if let progress = footer.sendAttemptProgress {
            Text("\(progress.attempt)/\(progress.total)")
              .font(.caption2)
          }
        }
      case .sent:
        // A DM `.sent` only means the radio queued the packet; a missing ACK can
        // still flip it to `.failed`, so it reads as in-flight. A channel `.sent`
        // has no ACK and is terminal success.
        if footer.isChannelMessage {
          Image(systemName: "checkmark.circle.fill")
            .font(.caption2)
        } else {
          spinner
        }
      case .delivered:
        Image(systemName: "checkmark.circle.fill")
          .font(.caption2)
      case .failed:
        Button {
          retryInvocationCounter &+= 1
          onRetry?()
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.caption2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: retryInvocationCounter)
      }
    }
    .foregroundStyle(color)
    .tint(color)
    .accessibilityLabel(MessageStatusText.text(for: footer))
  }

  private var spinner: some View {
    InFlightStatusSpinner()
  }
}

/// In-flight delivery mark beside the caption2 status line. The bubble label already
/// includes this status, so the indicator is not its own accessibility element.
private struct InFlightStatusSpinner: UIViewRepresentable {
  private static let side: CGFloat = 16

  func makeUIView(context: Context) -> Host {
    let host = Host()
    host.indicator.startAnimating()
    return host
  }

  func updateUIView(_ uiView: Host, context: Context) {
    uiView.indicator.color = uiView.tintColor
    if !uiView.indicator.isAnimating {
      uiView.indicator.startAnimating()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Host, context: Context) -> CGSize? {
    CGSize(width: Self.side, height: Self.side)
  }

  final class Host: UIView {
    let indicator = Indicator()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      clipsToBounds = false
      indicator.translatesAutoresizingMaskIntoConstraints = true
      addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: InFlightStatusSpinner.side, height: InFlightStatusSpinner.side)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let medium = indicator.intrinsicContentSize
      guard medium.width > 0, bounds.width > 0 else { return }
      indicator.transform = .identity
      indicator.bounds.size = medium
      indicator.center = CGPoint(x: bounds.midX, y: bounds.midY)
      let scale = bounds.width / medium.width
      indicator.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    override var isAccessibilityElement: Bool {
      get { false }
      set {}
    }

    override var accessibilityElementsHidden: Bool {
      get { true }
      set {}
    }
  }

  final class Indicator: UIActivityIndicatorView {
    init() {
      super.init(style: .medium)
      hidesWhenStopped = false
      isUserInteractionEnabled = false
    }

    required init(coder: NSCoder) {
      super.init(coder: coder)
      hidesWhenStopped = false
      isUserInteractionEnabled = false
    }

    override var isAccessibilityElement: Bool {
      get { false }
      set {}
    }

    override var accessibilityElementsHidden: Bool {
      get { true }
      set {}
    }
  }
}

/// Localized status text for the outgoing delivery state. The visual footer now
/// renders this state as an icon, but the string is still surfaced by
/// `UnifiedMessageBubble.accessibilityMessageLabel` and the status icon's own
/// accessibility label so VoiceOver conveys the same meaning.
enum MessageStatusText {
  static func text(for footer: MessageFooter) -> String {
    switch footer.status {
    case .pending, .sending:
      return L10n.Chats.Chats.Message.Status.sending
    case .sent:
      guard footer.isChannelMessage else {
        return L10n.Chats.Chats.Message.Status.sending
      }
      var parts: [String] = []
      if footer.heardRepeats > 0 {
        let repeatWord = footer.heardRepeats == 1
          ? L10n.Chats.Chats.Message.Repeat.singular
          : L10n.Chats.Chats.Message.Repeat.plural
        parts.append("\(footer.heardRepeats) \(repeatWord)")
      }
      if footer.sendCount > 1 {
        parts.append(L10n.Chats.Chats.Message.Status.sentMultiple(footer.sendCount))
      } else {
        parts.append(L10n.Chats.Chats.Message.Status.sent)
      }
      return parts.joined(separator: " • ")
    case .delivered:
      var parts: [String] = []
      if footer.heardRepeats > 0 {
        let repeatWord = footer.heardRepeats == 1
          ? L10n.Chats.Chats.Message.Repeat.singular
          : L10n.Chats.Chats.Message.Repeat.plural
        parts.append("\(footer.heardRepeats) \(repeatWord)")
      }
      parts.append(L10n.Chats.Chats.Message.Status.delivered)
      if footer.sendCount > 1 {
        parts.append(L10n.Chats.Chats.Message.Status.sentMultiple(footer.sendCount))
      }
      return parts.joined(separator: " • ")
    case .failed:
      return L10n.Chats.Chats.Message.Status.failed
    case .retrying:
      if let progress = footer.sendAttemptProgress {
        return L10n.Chats.Chats.Message.Status.retryingAttempt(progress.attempt, progress.total)
      }
      return L10n.Chats.Chats.Message.Status.retrying
    }
  }
}

private extension MessageFooter {
  var sendAttemptProgress: (attempt: Int, total: Int)? {
    guard maxRetryAttempts > 0 else { return nil }
    // The retry index starts at zero and the retry budget excludes the initial send.
    return (retryAttempt + 2, maxRetryAttempts + 1)
  }
}
