import Foundation

public enum ChannelRichDraft: Sendable, Equatable {
  case mcoImage(MCOImageChannelDraft)
  case meshSeq(MeshSeqChannelDraft)

  public var isSendable: Bool {
    switch self {
    case let .mcoImage(draft):
      draft.isSendable
    case let .meshSeq(draft):
      draft.isSendable
    }
  }

  public var isOverLimit: Bool {
    switch self {
    case let .mcoImage(draft):
      draft.isOverLimit
    case let .meshSeq(draft):
      draft.isOverLimit
    }
  }

  public static func evaluate(
    text: String,
    senderNameByteCount: Int,
    supportsChannelData: Bool?,
    senderName: String? = nil
  ) -> ChannelRichDraft? {
    if let imageDraft = MCOImageChannelDraft.evaluate(
      text: text,
      senderNameByteCount: senderNameByteCount,
      supportsChannelData: supportsChannelData
    ) {
      return .mcoImage(imageDraft)
    }
    if let seqDraft = MeshSeqChannelDraft.evaluate(
      text: text,
      senderNameByteCount: senderNameByteCount,
      supportsChannelData: supportsChannelData,
      senderName: senderName
    ) {
      return .meshSeq(seqDraft)
    }
    return nil
  }
}
