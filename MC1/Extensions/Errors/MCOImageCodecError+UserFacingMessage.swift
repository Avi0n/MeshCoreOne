import MC1Services

extension MCOImageCodecError {
  /// L10n-routed user-facing message for MCOimg codec errors.
  var userFacingMessage: String {
    switch self {
    case .damaged:
      L10n.Chats.Chats.Mcoimg.damaged
    case .unsupported:
      L10n.Chats.Chats.Mcoimg.unsupported
    }
  }
}
