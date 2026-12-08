import MC1Services

extension MeshSeqCodecError {
  var userFacingMessage: String {
    switch self {
    case .damaged:
      L10n.Chats.Chats.Meshseq.damaged
    case .unsupported:
      L10n.Chats.Chats.Meshseq.unsupported
    }
  }
}
