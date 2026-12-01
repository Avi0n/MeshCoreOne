import MC1Services
import SwiftUI

/// One packet in the Live Map feed. With `reservesLines` the row keeps its full height
/// whatever the packet, and a nil packet draws an invisible row of that height.
struct LiveMapFeedRow: View {
  private static let tileCornerRadius: CGFloat = 9
  private static let subtitleLines = 1
  private static let detailLines = 2
  /// An empty `Text` collapses to no height even when it reserves lines; a space keeps the line.
  private static let blankLine = " "

  @ScaledMetric(relativeTo: .subheadline) private var tileSize: CGFloat = 36

  let packet: LiveMapPacket?
  let route: LiveMapRoute
  let labels: RxLogHopLabels
  var reservesLines = false
  let onSelect: () -> Void

  private var payloadType: PayloadType {
    packet?.representative.payloadType ?? .unknown
  }

  var body: some View {
    Button(action: onSelect) {
      HStack(alignment: .top, spacing: 12) {
        LiveMapTypeTile(payloadType: payloadType, size: tileSize, cornerRadius: Self.tileCornerRadius)

        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline) {
            Text(payloadType.liveMapName)
              .font(.subheadline.weight(.semibold))
            if let packet, packet.repeatCount > 1 {
              Text(L10n.Tools.Tools.LiveMap.Feed.repeats(packet.repeatCount))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel(L10n.Tools.Tools.RxLog.receivedTimes(packet.repeatCount))
            }
            Spacer(minLength: 4)
            if let packet {
              Text(packet.representative.receivedAt, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          let subtitle = packet.flatMap { LiveMapPacketText.subtitle(for: $0.representative, route: route, labels: labels) }
          if subtitle != nil || reservesLines {
            Text(subtitle ?? Self.blankLine)
              .font(.subheadline)
              .lineLimit(Self.subtitleLines, reservesSpace: reservesLines)
          }
          let detail = packet.map { LiveMapPacketText.detail(for: $0.representative, route: route, labels: labels) } ?? ""
          Text(detail.isEmpty ? Self.blankLine : detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(Self.detailLines, reservesSpace: reservesLines)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .opacity(packet == nil ? 0 : 1)
    .disabled(packet == nil)
    .accessibilityHidden(packet == nil)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}
