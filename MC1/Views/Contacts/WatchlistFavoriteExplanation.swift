import MC1Services

enum WatchlistFavoriteExplanation {
  /// Favorite keeps a Watchlist node from being overwritten when the radio's node list is full.
  static func locksFavorite(
    supportsWatchlist: Bool,
    isMyNode: Bool,
    isFavorite: Bool,
    isVContact: Bool = false
  ) -> Bool {
    supportsWatchlist && isMyNode && isFavorite && !isVContact
  }

  static func text(
    supportsWatchlist: Bool,
    isMyNode: Bool,
    isFavorite: Bool,
    isVContact: Bool = false
  ) -> String? {
    guard locksFavorite(
      supportsWatchlist: supportsWatchlist,
      isMyNode: isMyNode,
      isFavorite: isFavorite,
      isVContact: isVContact
    ) else { return nil }
    return L10n.Localizable.Error.ContactService.removeFromWatchlistBeforeUnfavorite
  }

  static func actionsFooter(
    supportsWatchlist: Bool,
    isMyNode: Bool,
    isFavorite: Bool,
    isVContact: Bool = false
  ) -> String? {
    if let text = text(
      supportsWatchlist: supportsWatchlist,
      isMyNode: isMyNode,
      isFavorite: isFavorite,
      isVContact: isVContact
    ) { return text }
    guard supportsWatchlist, !isMyNode, !isVContact else { return nil }
    return L10n.Contacts.Contacts.Watchlist.addMarksFavorite
  }
}
