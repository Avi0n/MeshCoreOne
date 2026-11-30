import MC1Services
import SwiftUI

/// The selected packet: what it is, how it arrived, and one Path per distinct route.
struct LiveMapPacketDetailView: View {
  private static let tileCornerRadius: CGFloat = 10

  @ScaledMetric(relativeTo: .title3) private var tileSize: CGFloat = 44

  let arrivals: [RxLogEntryDTO]
  let routes: [LiveMapRoute]
  let labels: RxLogHopLabels
  let onClose: () -> Void

  private var entry: RxLogEntryDTO? {
    arrivals.first
  }

  var body: some View {
    if let entry {
      VStack(alignment: .leading, spacing: 16) {
        header(entry)
        facts(entry)
        ForEach(Array(routes.enumerated()), id: \.offset) { index, route in
          pathSection(route, title: routes.count > 1
            ? L10n.Tools.Tools.LiveMap.Detail.pathNumbered(index + 1)
            : L10n.Tools.Tools.LiveMap.Detail.path)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func header(_ entry: RxLogEntryDTO) -> some View {
    let style = LiveMapPacketStyle(entry.payloadType)
    return HStack(alignment: .top, spacing: 12) {
      LiveMapTypeTile(style: style, size: tileSize, cornerRadius: Self.tileCornerRadius)
      VStack(alignment: .leading, spacing: 2) {
        Text(style.name)
          .font(.title3.bold())
          .accessibilityAddTraits(.isHeader)
        if let route = routes.first, let subtitle = LiveMapPacketText.subtitle(for: entry, route: route, labels: labels) {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      Button(action: onClose) {
        Label(L10n.Tools.Tools.LiveMap.close, systemImage: "xmark")
          .labelStyle(.iconOnly)
      }
      .liquidGlassSecondaryButtonStyle()
      .buttonBorderShape(.circle)
      .controlSize(.large)
    }
  }

  private func facts(_ entry: RxLogEntryDTO) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
      fact(L10n.Tools.Tools.LiveMap.Detail.received, entry.receivedAt.formatted(date: .abbreviated, time: .standard))
      if let snr = entry.snrDisplayString {
        fact(L10n.Tools.Tools.LiveMap.Detail.snr, snr)
      }
      if let rssi = entry.rssi {
        fact(L10n.Tools.Tools.LiveMap.Detail.rssi, L10n.Tools.Tools.LiveMap.Detail.rssiValue(rssi))
      }
      fact(
        L10n.Tools.Tools.LiveMap.Detail.hops,
        "\(labels.hopCountLabel(for: entry)) · \(entry.isFlood ? L10n.Tools.Tools.RxLog.flood : L10n.Tools.Tools.RxLog.direct)"
      )
      if arrivals.count > 1 {
        fact(L10n.Tools.Tools.LiveMap.Detail.arrivals, arrivals.count.formatted())
      }
    }
    .font(.subheadline)
  }

  private func fact(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label)
        .foregroundStyle(.secondary)
      Text(value)
    }
    .accessibilityElement(children: .combine)
  }

  private func pathSection(_ route: LiveMapRoute, title: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      if let origin = route.origin {
        pathRow(
          name: origin.name,
          note: origin.confidence == .exact
            ? L10n.Tools.Tools.LiveMap.Detail.sender
            : L10n.Tools.Tools.LiveMap.Detail.senderUncertain,
          hash: nil,
          isUncertain: origin.confidence.isUncertain
        )
      }
      ForEach(Array(route.hops.enumerated()), id: \.offset) { _, hop in
        pathRow(
          name: LiveMapPacketText.hopName(hop, labels: labels),
          note: LiveMapPacketText.confidenceNote(for: hop),
          hash: hop.hash.uppercaseHexString(),
          isUncertain: hop.confidence.isUncertain || hop.isAhead
        )
      }
      if route.hops.isEmpty, route.origin == nil {
        Text(L10n.Tools.Tools.LiveMap.Detail.noPath)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      pathRow(name: L10n.Tools.Tools.RxLog.pathYou, note: nil, hash: nil, isUncertain: false)
    }
  }

  private func pathRow(name: String, note: String?, hash: String?, isUncertain: Bool) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Image(systemName: isUncertain ? "circle.dashed" : "circle.fill")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(name)
          .font(.subheadline)
        if let note {
          Text(note)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if let hash {
        Text(hash)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}
