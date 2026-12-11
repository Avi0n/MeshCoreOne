import Foundation

/// Per-release What's New notes, keyed by the `major.minor` they belong to. Add a
/// release as one `WhatsNewRelease` plus its `L10n` strings; it presents once on upgrade.
enum WhatsNewCatalog {
  static let releases: [WhatsNewRelease] = [
    WhatsNewRelease(
      version: WhatsNewVersion(major: 1, minor: 9),
      items: [
        WhatsNewItem(
          symbol: "magnifyingglass",
          title: L10n.WhatsNew.WhatsNew.MessageSearch.title,
          description: L10n.WhatsNew.WhatsNew.MessageSearch.description
        ),
        WhatsNewItem(
          symbol: "text.bubble",
          title: L10n.WhatsNew.WhatsNew.QuickReplies.title,
          description: L10n.WhatsNew.WhatsNew.QuickReplies.description
        ),
        WhatsNewItem(
          symbol: "square.grid.3x3",
          title: L10n.WhatsNew.WhatsNew.MaidenheadGrid.title,
          description: L10n.WhatsNew.WhatsNew.MaidenheadGrid.description
        ),
        WhatsNewItem(
          symbol: "hand.tap",
          title: L10n.WhatsNew.WhatsNew.MessageActions.title,
          description: L10n.WhatsNew.WhatsNew.MessageActions.description
        ),
        WhatsNewItem(
          symbol: "paintbrush",
          title: L10n.WhatsNew.WhatsNew.Spruce.title,
          description: L10n.WhatsNew.WhatsNew.Spruce.description
        ),
        WhatsNewItem(
          symbol: "sparkles",
          title: L10n.WhatsNew.WhatsNew.MoreChanges.title,
          description: L10n.WhatsNew.WhatsNew.MoreChanges.description
        )
      ],
      releaseNotesURL: URL(string: "https://github.com/MeshCore-One/MeshCoreOne/releases/tag/v1.9.0")!
    ),
    WhatsNewRelease(
      version: WhatsNewVersion(major: 1, minor: 8),
      items: [
        WhatsNewItem(
          symbol: "server.rack",
          title: L10n.WhatsNew.WhatsNew.Watchlist.title,
          description: L10n.WhatsNew.WhatsNew.Watchlist.description
        ),
        WhatsNewItem(
          symbol: "map",
          title: L10n.WhatsNew.WhatsNew.LiveMap.title,
          description: L10n.WhatsNew.WhatsNew.LiveMap.description
        ),
        WhatsNewItem(
          symbol: "paintpalette",
          title: L10n.WhatsNew.WhatsNew.PixelPaint.title,
          description: L10n.WhatsNew.WhatsNew.PixelPaint.description
        ),
        WhatsNewItem(
          symbol: "waveform.badge.magnifyingglass",
          title: L10n.WhatsNew.WhatsNew.RxLog.title,
          description: L10n.WhatsNew.WhatsNew.RxLog.description
        )
      ],
      releaseNotesURL: URL(string: "https://github.com/Avi0n/MeshCoreOne/releases/tag/v1.8.0")!
    ),
    WhatsNewRelease(
      version: WhatsNewVersion(major: 1, minor: 7),
      items: [
        WhatsNewItem(
          symbol: "line.3.horizontal.decrease",
          title: L10n.WhatsNew.WhatsNew.BlocksAndFilters.title,
          description: L10n.WhatsNew.WhatsNew.BlocksAndFilters.description
        ),
        WhatsNewItem(
          symbol: "paperplane",
          title: L10n.WhatsNew.WhatsNew.DirectMessages.title,
          description: L10n.WhatsNew.WhatsNew.DirectMessages.description
        ),
        WhatsNewItem(
          symbol: "gauge.with.dots.needle.67percent",
          title: L10n.WhatsNew.WhatsNew.NodeTelemetry.title,
          description: L10n.WhatsNew.WhatsNew.NodeTelemetry.description
        ),
        WhatsNewItem(
          symbol: "platter.filled.bottom.and.arrow.down.iphone",
          title: L10n.WhatsNew.WhatsNew.LiveActivity.title,
          description: L10n.WhatsNew.WhatsNew.LiveActivity.description
        )
      ],
      releaseNotesURL: URL(string: "https://github.com/Avi0n/MeshCoreOne/releases/tag/v1.7.0")!
    ),
    WhatsNewRelease(
      version: WhatsNewVersion(major: 1, minor: 6),
      items: [
        WhatsNewItem(
          symbol: "pin",
          title: L10n.WhatsNew.WhatsNew.PinnedChats.title,
          description: L10n.WhatsNew.WhatsNew.PinnedChats.description
        ),
        WhatsNewItem(
          symbol: "envelope.badge",
          title: L10n.WhatsNew.WhatsNew.ReadAndUnread.title,
          description: L10n.WhatsNew.WhatsNew.ReadAndUnread.description
        ),
        WhatsNewItem(
          symbol: "ipad.and.iphone",
          title: L10n.WhatsNew.WhatsNew.IPhoneDuo.title,
          description: L10n.WhatsNew.WhatsNew.IPhoneDuo.description
        ),
        // Flipping the landscape glyph puts its home indicator on top, which is the tab bar.
        WhatsNewItem(
          symbol: "ipad.landscape",
          title: L10n.WhatsNew.WhatsNew.IPadTabBar.title,
          description: L10n.WhatsNew.WhatsNew.IPadTabBar.description,
          flipsSymbolVertically: true
        ),
        WhatsNewItem(
          symbol: "slider.horizontal.3",
          title: L10n.WhatsNew.WhatsNew.AdvancedMapFilters.title,
          description: L10n.WhatsNew.WhatsNew.AdvancedMapFilters.description
        ),
        WhatsNewItem(
          symbol: "arrow.left.arrow.right",
          title: L10n.WhatsNew.WhatsNew.BluetoothAndWiFi.title,
          description: L10n.WhatsNew.WhatsNew.BluetoothAndWiFi.description
        ),
        WhatsNewItem(
          symbol: "list.bullet",
          title: L10n.WhatsNew.WhatsNew.MoreChanges.title,
          description: L10n.WhatsNew.WhatsNew.MoreChanges.description
        )
      ],
      releaseNotesURL: URL(string: "https://github.com/Avi0n/MeshCoreOne/releases/tag/v1.6.0")!
    ),
    WhatsNewRelease(
      version: WhatsNewVersion(major: 1, minor: 5),
      items: [
        WhatsNewItem(
          symbol: "point.topleft.down.to.point.bottomright.curvepath",
          title: L10n.WhatsNew.WhatsNew.PathDetails.title,
          description: L10n.WhatsNew.WhatsNew.PathDetails.description
        ),
        WhatsNewItem(
          symbol: "face.smiling",
          title: L10n.WhatsNew.WhatsNew.WhoReacted.title,
          description: L10n.WhatsNew.WhatsNew.WhoReacted.description
        ),
        WhatsNewItem(
          symbol: "bolt",
          title: L10n.WhatsNew.WhatsNew.FasterChatLoading.title,
          description: L10n.WhatsNew.WhatsNew.FasterChatLoading.description
        )
      ],
      releaseNotesURL: URL(string: "https://github.com/Avi0n/MeshCoreOne/releases/tag/v1.5.0")!
    )
  ]
}
