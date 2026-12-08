import Foundation
import MC1Services

extension MeshSeqContent {
  var accessibilityLabel: String {
    switch self {
    case let .sequence(summary):
      let rounded = max(0, Int(summary.durationSeconds.rounded()))
      let durationString = "\(rounded / 60):\(String(format: "%02d", rounded % 60))"
      if let message = summary.message, !message.isEmpty {
        return L10n.Chats.Chats.Meshseq.voiceOverSummaryTitled(message, durationString, summary.bpm)
      }
      return L10n.Chats.Chats.Meshseq.voiceOverSummary(durationString, summary.bpm)
    case .unsupported:
      return L10n.Chats.Chats.Meshseq.unsupported
    case .damaged:
      return L10n.Chats.Chats.Meshseq.damaged
    }
  }
}
