import MC1Services
import SwiftUI

/// Input bar for chat conversations, configured per conversation type.
struct ChatConversationInputBar: View {
  let conversationType: ChatConversationType
  @Binding var composingText: String
  @Binding var focusRequest: Int
  let nodeNameByteCount: Int
  let onSend: (String) async -> Bool
  let onWillSend: () -> Void
  let onNotAdmitted: () -> Void

  @Environment(\.appState) private var appState
  @State private var drawing = PixelPaintDraft()
  @State private var isShowingPainter = false
  @State private var channelDraftCache = ChannelDraftCache()
  @State private var directDraftCache = UnicastMeshSeqBudgetCache()

  var body: some View {
    inputBar
      .fullScreenCover(isPresented: $isShowingPainter) {
        PixelPaintEditor(draft: drawing, transport: drawingTransport, senderName: senderName, onSend: sendDrawing)
      }
      .onChange(of: conversationType.coordinatorID) { oldID, _ in
        appState.meshSeqPlaybackController.stop(ifTargetMatches: .draft(scope: .chat(oldID)))
        drawing.remove()
        isShowingPainter = false
      }
      .onChange(of: composingText) { _, _ in
        let draftScope = MeshSeqPlaybackScope.chat(conversationType.coordinatorID)
        appState.meshSeqPlaybackController.stop(ifTargetMatches: .draft(scope: draftScope))
      }
      .onDisappear {
        appState.meshSeqPlaybackController.stop(ifTargetMatches: .draft(scope: .chat(conversationType.coordinatorID)))
        drawing.remove()
      }
  }

  @ViewBuilder
  private var inputBar: some View {
    switch conversationType {
    case .dm:
      let cachedDirectSeqCanSend = directDraftCache.canSend(for: composingText)
      ChatInputBar(
        text: $composingText,
        focusRequest: focusRequest,
        placeholder: L10n.Chats.Chats.Input.Placeholder.directMessage,
        maxBytes: ProtocolLimits.maxDirectMessageLength,
        externalBudgetCanSend: cachedDirectSeqCanSend.map { cached in
          { candidate in
            candidate == composingText ? cached : (directDraftCache.canSend(for: candidate) ?? (candidate.utf8.count <= ProtocolLimits.maxDirectMessageLength))
          }
        },
        isEncrypted: true,
        leading: {
          ChatShareMenu(
            effectiveRegionName: effectiveRegionName,
            onInsert: { appendToDraft($0, focusComposer: true) },
            onInsertQuickMessage: { appendToDraft($0, focusComposer: false) },
            onPaint: openPainter
          )
        },
        onSend: send
      )

    case let .channel(channel):
      let maxBytes = ProtocolLimits.maxChannelMessageLength(
        nodeNameByteCount: effectiveChannelNodeNameByteCount
      )
      let channelDraft = evaluateChannelDraft(for: composingText)
      let draftScope = MeshSeqPlaybackScope.chat(conversationType.coordinatorID)
      ChatInputBar(
        text: $composingText,
        focusRequest: focusRequest,
        placeholder: conversationType.isPublicStyleChannel
          ? L10n.Chats.Chats.Channel.typePublic
          : L10n.Chats.Chats.Channel.typePrivate,
        maxBytes: maxBytes,
        externalBudgetCanSend: channelDraft != nil ? { canSendChannelDraft($0, maxBytes: maxBytes) } : nil,
        isEncrypted: channel.isEncryptedChannel,
        leading: {
          ChatShareMenu(
            effectiveRegionName: effectiveRegionName,
            onInsert: { appendToDraft($0, focusComposer: true) },
            onInsertQuickMessage: { appendToDraft($0, focusComposer: false) },
            onPaint: openPainter
          )
        },
        header: {
          if let channelDraft {
            ChannelRichDraftPreviewStrip(
              draft: channelDraft,
              playbackScope: draftScope,
              isReady: isChannelReady,
              onClear: {
                appState.meshSeqPlaybackController.stop(ifTargetMatches: .draft(scope: draftScope))
                composingText = ""
              }
            )
            .environment(\.meshSeqPlayback, appState.meshSeqPlaybackController)
          }
        },
        onSend: send
      )
    }
  }

  private var effectiveRegionName: String? {
    conversationType.effectiveRegionName(
      deviceDefaultFloodScopeName: matchingConnectedDevice?.defaultFloodScopeName
    )
  }

  private var matchingConnectedDevice: DeviceDTO? {
    guard let device = appState.connectedDevice, device.radioID == conversationType.radioID else { return nil }
    return device
  }

  private var effectiveChannelNodeNameByteCount: Int {
    matchingConnectedDevice?.nodeName.utf8.count ?? nodeNameByteCount
  }

  private var isChannelReady: Bool {
    appState.connectionState == .ready && matchingConnectedDevice != nil
  }

  private func evaluateChannelDraft(for text: String) -> ChannelRichDraft? {
    let key = ChannelDraftKey(
      text: text,
      nodeNameByteCount: effectiveChannelNodeNameByteCount,
      supportsChannelData: matchingConnectedDevice?.supportsChannelData,
      senderName: matchingConnectedDevice?.nodeName
    )
    return channelDraftCache.draft(for: key)
  }

  private func canSendChannelDraft(_ text: String, maxBytes: Int) -> Bool {
    if let draft = evaluateChannelDraft(for: text) {
      return draft.isSendable
    }
    return text.utf8.count <= maxBytes
  }

  private func openPainter() {
    guard !drawing.isSubmitting else { return }
    ChatKeyboardLift.resignFirstResponder()
    isShowingPainter = true
  }

  private var drawingTransport: PixelPaintTransport {
    let isChannel = if case .channel = conversationType { true } else { false }
    return PixelPaintTransport(
      isChannel: isChannel,
      supportsChannelData: matchingConnectedDevice?.supportsChannelData == true
    )
  }

  private var senderName: String {
    matchingConnectedDevice?.nodeName ?? ""
  }

  private func sendDrawing() {
    let transport = drawingTransport
    let radioID = conversationType.radioID
    let ready = {
      appState.connectionState == .ready && appState.connectedDevice?.radioID == radioID
    }
    guard let attempt = drawing.begin(isReady: ready) else { return }
    let task = Task {
      await drawing.run(
        attempt,
        transport: transport,
        senderName: { senderName },
        isReady: ready,
        onSend: onSend,
        onWillSend: onWillSend,
        onAdmitted: { isShowingPainter = false }
      )
    }
    drawing.track(task)
  }

  private func send(_ text: String) {
    appState.meshSeqPlaybackController.stop(ifTargetMatches: .draft(scope: .chat(conversationType.coordinatorID)))
    let draft = $composingText
    onWillSend()
    Task {
      guard await !onSend(text) else { return }
      let newerText = draft.wrappedValue
      draft.wrappedValue = newerText.isEmpty ? text : text + "\n" + newerText
      onNotAdmitted()
    }
  }

  /// Insert text into the composer with a separating space when needed.
  private func appendToDraft(_ shared: String, focusComposer: Bool) {
    if !composingText.isEmpty, let last = composingText.last, !last.isWhitespace {
      composingText.append(" ")
    }
    composingText.append(shared)
    if focusComposer {
      focusRequest += 1
    }
  }

  private struct ChannelDraftKey: Equatable {
    let text: String
    let nodeNameByteCount: Int
    let supportsChannelData: Bool?
    let senderName: String?
  }

  @MainActor
  private final class ChannelDraftCache {
    private var lastKey: ChannelDraftKey?
    private var lastDraft: ChannelRichDraft?

    func draft(for key: ChannelDraftKey) -> ChannelRichDraft? {
      if lastKey == key { return lastDraft }
      let evaluated = ChannelRichDraft.evaluate(
        text: key.text,
        senderNameByteCount: key.nodeNameByteCount,
        supportsChannelData: key.supportsChannelData,
        senderName: key.senderName
      )
      lastKey = key
      lastDraft = evaluated
      return evaluated
    }
  }

  @MainActor
  private final class UnicastMeshSeqBudgetCache {
    private var lastText: String?
    private var lastCanSend: Bool?

    func canSend(for text: String) -> Bool? {
      if lastText == text { return lastCanSend }
      let evaluated = MeshSeqCodec.unicastDraftCanSend(
        text,
        maxBytes: ProtocolLimits.maxDirectMessageLength
      )
      lastText = text
      lastCanSend = evaluated
      return evaluated
    }
  }
}
