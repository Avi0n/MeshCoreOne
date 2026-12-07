import MC1Services

enum IncomingHopDetail {
  static func hopLabel(for message: MessageDTO) -> String? {
    if message.isDirectRouted {
      return L10n.Chats.Chats.Message.Hops.direct
    }
    guard let hopCount = message.hopCount else { return nil }
    return "\(hopCount)"
  }
}
