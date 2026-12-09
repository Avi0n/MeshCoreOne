import Foundation

enum MeshSeqPlaybackTarget: Hashable, Sendable {
  case message(id: UUID, index: Int = 0, scope: MeshSeqPlaybackScope)
  case draft(scope: MeshSeqPlaybackScope)

  var scope: MeshSeqPlaybackScope {
    switch self {
    case let .message(_, _, scope), let .draft(scope):
      scope
    }
  }

  var messageID: UUID? {
    switch self {
    case let .message(id, _, _):
      id
    case .draft:
      nil
    }
  }
}
