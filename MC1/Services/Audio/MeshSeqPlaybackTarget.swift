import Foundation

enum MeshSeqPlaybackTarget: Hashable, Sendable {
  case message(id: UUID, scope: MeshSeqPlaybackScope)
  case draft(scope: MeshSeqPlaybackScope)

  var scope: MeshSeqPlaybackScope {
    switch self {
    case let .message(_, scope), let .draft(scope):
      scope
    }
  }

  var messageID: UUID? {
    switch self {
    case let .message(id, _):
      id
    case .draft:
      nil
    }
  }
}
