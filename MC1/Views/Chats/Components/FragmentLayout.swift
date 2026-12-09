import Foundation
import MC1Services

/// `.text`, `.inlineImage`, and `.mcoImage` render in `BubbleFragmentStack`; every other kind is a sibling in `UnifiedMessageBubble`.
/// Computed from `item.content` and excluded from `MessageItem` equality.
struct FragmentLayout {
  struct IndexedMeshSeq: Hashable, Sendable, Identifiable {
    let index: Int
    let content: MeshSeqContent
    var id: Int {
      index
    }
  }

  /// The single text fragment that fills the bubble box, if any.
  let textPayload: MessageTextPayload?

  /// The single inline image attached to the bubble box, if any.
  let inlineImage: InlineImage?

  /// The single MCOimg attached to the bubble box, if any.
  let mcoImage: MCOImageContent?

  /// Playable/annotated MeshSeq sequences attached to the bubble box, in document order.
  let meshSeqs: [IndexedMeshSeq]

  /// Fragments below the box, in document order, excluding box-resident content.
  let siblings: [MessageFragment]

  init(content: [MessageFragment]) {
    var textPayload: MessageTextPayload?
    var inlineImage: InlineImage?
    var mcoImage: MCOImageContent?
    var meshSeqs: [IndexedMeshSeq] = []
    var siblings: [MessageFragment] = []

    for fragment in content {
      switch fragment {
      case let .text(payload):
        if textPayload == nil { textPayload = payload }
      case let .inlineImage(image):
        if inlineImage == nil { inlineImage = image }
      case let .mcoImage(image):
        if mcoImage == nil { mcoImage = image }
      case let .meshSeq(sequence):
        meshSeqs.append(IndexedMeshSeq(index: meshSeqs.count, content: sequence))
      case .linkPreview, .mapPreview, .malwareWarning, .reactionSummary:
        siblings.append(fragment)
      }
    }

    self.textPayload = textPayload
    self.inlineImage = inlineImage
    self.mcoImage = mcoImage
    self.meshSeqs = meshSeqs
    self.siblings = siblings
  }
}
