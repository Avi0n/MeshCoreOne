import MC1Services
import SwiftUI

/// Input bar for chat conversations, configured per conversation type.
struct ChatConversationInputBar: View {
  let conversationType: ChatConversationType
  @Binding var composingText: String
  @Binding var focusRequest: Int
  /// The DM keep-trying toggle. Channels have no ACK, so they never show it.
  var backoffRetryArmed: Binding<Bool> = .constant(false)
  let nodeNameByteCount: Int
  let onSend: (String) async -> Bool
  let onWillSend: () -> Void
  let onNotAdmitted: () -> Void

  @Environment(\.appState) private var appState
  @State private var drawing = PixelPaintDraft()
  @State private var isShowingPainter = false
  @State private var channelDraftCache = ChannelDraftCache()

  var body: some View {
    inputBar
      .fullScreenCover(isPresented: $isShowingPainter) {
        PixelPaintEditor(draft: drawing, transport: drawingTransport, senderName: senderName, onSend: sendDrawing)
      }
      .onChange(of: conversationType.coordinatorID) {
        drawing.remove()
        isShowingPainter = false
      }
      .onDisappear { drawing.remove() }
  }

  @ViewBuilder
  private var inputBar: some View {
    switch conversationType {
    case .dm:
      ChatInputBar(
        text: $composingText,
        focusRequest: focusRequest,
        placeholder: L10n.Chats.Chats.Input.Placeholder.directMessage,
        maxBytes: ProtocolLimits.maxDirectMessageLength,
        isEncrypted: true,
        leading: {
          HStack(spacing: 12) {
            ChatShareMenu(onInsert: insertShared, onPaint: openPainter)
            BackoffRetryToggle(isArmed: backoffRetryArmed)
          }
        },
        onSend: send
      )

    case let .channel(channel):
      let maxBytes = ProtocolLimits.maxChannelMessageLength(
        nodeNameByteCount: effectiveChannelNodeNameByteCount
      )
      let channelDraft = evaluateChannelDraft(for: composingText)
      VStack(spacing: 0) {
        if let channelDraft {
          ChannelMCOImagePreviewStrip(
            draft: channelDraft,
            isReady: isChannelReady,
            onClear: { composingText = "" }
          )
        }
        ChatInputBar(
          text: $composingText,
          focusRequest: focusRequest,
          placeholder: conversationType.isPublicStyleChannel
            ? L10n.Chats.Chats.Channel.typePublic
            : L10n.Chats.Chats.Channel.typePrivate,
          maxBytes: maxBytes,
          externalBudgetCanSend: channelDraft != nil ? { canSendChannelDraft($0, maxBytes: maxBytes) } : nil,
          isEncrypted: channel.isEncryptedChannel,
          leading: { ChatShareMenu(onInsert: insertShared, onPaint: openPainter) },
          onSend: send
        )
      }
    }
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

  private func evaluateChannelDraft(for text: String) -> MCOImageChannelDraft? {
    let key = ChannelDraftKey(
      text: text,
      nodeNameByteCount: effectiveChannelNodeNameByteCount,
      supportsChannelData: matchingConnectedDevice?.supportsChannelData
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
    let draft = $composingText
    onWillSend()
    Task {
      guard await !onSend(text) else { return }
      let newerText = draft.wrappedValue
      draft.wrappedValue = newerText.isEmpty ? text : text + "\n" + newerText
      onNotAdmitted()
    }
  }

  /// Insert shared text with a separating space when needed, then request composer focus.
  private func insertShared(_ shared: String) {
    if !composingText.isEmpty, let last = composingText.last, !last.isWhitespace {
      composingText.append(" ")
    }
    composingText.append(shared)
    focusRequest += 1
  }

  private struct ChannelDraftKey: Equatable {
    let text: String
    let nodeNameByteCount: Int
    let supportsChannelData: Bool?
  }

  @MainActor
  private final class ChannelDraftCache {
    private var lastKey: ChannelDraftKey?
    private var lastDraft: MCOImageChannelDraft?

    func draft(for key: ChannelDraftKey) -> MCOImageChannelDraft? {
      if lastKey == key { return lastDraft }
      let evaluated = MCOImageChannelDraft.evaluate(
        text: key.text,
        senderNameByteCount: key.nodeNameByteCount,
        supportsChannelData: key.supportsChannelData
      )
      lastKey = key
      lastDraft = evaluated
      return evaluated
    }
  }
}
