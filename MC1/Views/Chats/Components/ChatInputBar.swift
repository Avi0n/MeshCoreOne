import MC1Services
import SwiftUI
import UIKit

enum ChatInputMetrics {
  /// Shared height for the compose field and its flanking glass buttons so the three controls align.
  static let controlHeight: CGFloat = 36
  /// Corner radius of the compose field, shared by its iOS 26 glass capsule and its outlined
  /// legacy form.
  static let fieldCornerRadius: CGFloat = 20
  /// Hairline width for the legacy field's outline.
  static let fieldBorderWidth: CGFloat = 1
  /// Show the inline counter once the draft is within this many bytes of the cap.
  static let counterThresholdBytes = 20
  static let headerSpacing: CGFloat = 6
  static let controlSpacing: CGFloat = 12
  static let verticalPadding: CGFloat = 8
  /// Kept below `headerSpacing` so the header strip shares sampling without bridging into the buttons.
  static let glassContainerSpacing: CGFloat = 4
}

/// Opaque plate behind the compose controls before iOS 26. `nil` on iOS 26+ so the
/// field and send button can sample the timeline through a themed canvas.
enum ChatInputBarChrome {
  static func opaqueFill(themedCanvas: Color?) -> Color? {
    if #available(iOS 26.0, *) {
      return nil
    }
    return themedCanvas ?? Color(.systemBackground)
  }
}

struct ChatInputBar<Leading: View, Header: View>: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Binding var text: String
  /// Focus-request token forwarded to the composer; see `ChatComposerTextView`.
  let focusRequest: Int
  let placeholder: String
  let maxBytes: Int
  /// Overrides the UTF-8 byte gate and hides the inline counter when an external strip owns budget UI.
  let externalBudgetCanSend: ((String) -> Bool)?
  let isEncrypted: Bool
  @ViewBuilder let leading: () -> Leading
  @ViewBuilder let header: () -> Header
  let onSend: (String) -> Void

  @State private var isCoolingDown = false
  @State private var sendInvocationCounter: Int = 0
  @State private var composerProxy = ChatComposerProxy()
  @Namespace private var glassNamespace

  init(
    text: Binding<String>,
    focusRequest: Int,
    placeholder: String,
    maxBytes: Int,
    externalBudgetCanSend: ((String) -> Bool)? = nil,
    isEncrypted: Bool,
    @ViewBuilder leading: @escaping () -> Leading,
    @ViewBuilder header: @escaping () -> Header,
    onSend: @escaping (String) -> Void
  ) {
    _text = text
    self.focusRequest = focusRequest
    self.placeholder = placeholder
    self.maxBytes = maxBytes
    self.externalBudgetCanSend = externalBudgetCanSend
    self.isEncrypted = isEncrypted
    self.leading = leading
    self.header = header
    self.onSend = onSend
  }

  private var byteCount: Int {
    text.utf8.count
  }

  private var isOverLimit: Bool {
    byteCount > maxBytes
  }

  private var shouldShowCharacterCount: Bool {
    externalBudgetCanSend == nil && byteCount >= maxBytes - ChatInputMetrics.counterThresholdBytes
  }

  private var passesBudget: Bool {
    externalBudgetCanSend?(text) ?? !isOverLimit
  }

  var body: some View {
    let isSendable = canSend
    LiquidGlassContainer(spacing: ChatInputMetrics.glassContainerSpacing) {
      VStack(spacing: ChatInputMetrics.headerSpacing) {
        header()
        HStack(alignment: .bottom, spacing: ChatInputMetrics.controlSpacing) {
          leading()
          ChatInputTextField(
            text: $text,
            placeholder: placeholder,
            focusRequest: focusRequest,
            isEncrypted: isEncrypted,
            proxy: composerProxy,
            onSend: handleHardwareSend,
            glassNamespace: glassNamespace
          )
          if isSendable || shouldShowCharacterCount {
            ChatSendButtonWithCounter(
              canSend: isSendable,
              isOverLimit: isOverLimit,
              shouldShowCharacterCount: shouldShowCharacterCount,
              byteCount: byteCount,
              maxBytes: maxBytes,
              onSend: send,
              glassNamespace: glassNamespace
            )
          }
        }
      }
    }
    .padding(.horizontal)
    .padding(.vertical, ChatInputMetrics.verticalPadding)
    .inputBarBackground(themedCanvas: theme.surfaces?.canvas)
    .sensoryFeedback(.start, trigger: sendInvocationCounter)
    .animation(.smooth(duration: 0.28), value: isSendable)
    .animation(.smooth(duration: 0.28), value: shouldShowCharacterCount)
    .onChange(of: isEncrypted) { wasEncrypted, isEncrypted in
      // A draft has no label, so a change to cleartext is spoken on its own.
      guard wasEncrypted, !isEncrypted, !text.isEmpty else { return }
      UIAccessibility.post(notification: .announcement, argument: L10n.Chats.Chats.Input.notEncrypted)
    }
  }

  private var canSend: Bool {
    !isCoolingDown &&
      appState.connectionState == .ready &&
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
      passesBudget
  }

  /// Hardware Return: `true` consumes it and sends under the same gates as the send
  /// button; `false` inserts a newline. The composer keeps focus itself.
  private func handleHardwareSend() -> Bool {
    guard canSend else { return false }
    send()
    return true
  }

  private func send() {
    composerProxy.commitPendingInput()
    let captured = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !captured.isEmpty else { return }
    let stillSendable = externalBudgetCanSend?(captured) ?? (captured.utf8.count <= maxBytes)
    guard stillSendable else { return }
    isCoolingDown = true
    text = ""
    sendInvocationCounter &+= 1
    onSend(captured)
    Task {
      try? await Task.sleep(for: .seconds(1))
      isCoolingDown = false
    }
  }
}

extension ChatInputBar where Header == EmptyView {
  init(
    text: Binding<String>,
    focusRequest: Int,
    placeholder: String,
    maxBytes: Int,
    externalBudgetCanSend: ((String) -> Bool)? = nil,
    isEncrypted: Bool,
    @ViewBuilder leading: @escaping () -> Leading,
    onSend: @escaping (String) -> Void
  ) {
    self.init(
      text: text,
      focusRequest: focusRequest,
      placeholder: placeholder,
      maxBytes: maxBytes,
      externalBudgetCanSend: externalBudgetCanSend,
      isEncrypted: isEncrypted,
      leading: leading,
      header: { EmptyView() },
      onSend: onSend
    )
  }
}

extension ChatInputBar where Leading == EmptyView, Header == EmptyView {
  init(
    text: Binding<String>,
    focusRequest: Int,
    placeholder: String,
    maxBytes: Int,
    externalBudgetCanSend: ((String) -> Bool)? = nil,
    isEncrypted: Bool,
    onSend: @escaping (String) -> Void
  ) {
    self.init(
      text: text,
      focusRequest: focusRequest,
      placeholder: placeholder,
      maxBytes: maxBytes,
      externalBudgetCanSend: externalBudgetCanSend,
      isEncrypted: isEncrypted,
      leading: { EmptyView() },
      header: { EmptyView() },
      onSend: onSend
    )
  }
}

// MARK: - Extracted Views

private struct ChatInputTextField: View {
  @Binding var text: String
  let placeholder: String
  let focusRequest: Int
  let isEncrypted: Bool
  let proxy: ChatComposerProxy
  let onSend: () -> Bool
  let glassNamespace: Namespace.ID

  var body: some View {
    ChatComposerTextView(
      text: $text,
      focusRequest: focusRequest,
      isEncrypted: isEncrypted,
      proxy: proxy,
      onSend: onSend
    )
    .frame(maxWidth: .infinity, minHeight: ChatInputMetrics.controlHeight)
    .overlay(alignment: .topLeading) {
      if text.isEmpty {
        Text(placeholder)
          .font(.body)
          .foregroundStyle(Color(uiColor: .placeholderText))
          .padding(.top, ChatComposerUITextView.verticalInset)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, 28)
    .overlay(alignment: .trailing) {
      Image(systemName: isEncrypted ? "lock.fill" : "lock.open.fill")
        .font(.footnote)
        .foregroundStyle(isEncrypted ? .blue : .orange)
        .padding(.trailing, 10)
        .accessibilityHidden(true)
    }
    .textFieldBackground()
    .liquidGlassID("chatComposer", in: glassNamespace)
  }
}

private struct ChatSendButtonWithCounter: View {
  let canSend: Bool
  let isOverLimit: Bool
  let shouldShowCharacterCount: Bool
  let byteCount: Int
  let maxBytes: Int
  let onSend: () -> Void
  let glassNamespace: Namespace.ID

  var body: some View {
    VStack(spacing: 4) {
      if canSend {
        ChatSendButton(onSend: onSend)
          .liquidGlassID("chatSend", in: glassNamespace)
          .transition(chatSendButtonTransition)
      }
      if shouldShowCharacterCount {
        ChatCharacterCountLabel(
          byteCount: byteCount,
          maxBytes: maxBytes,
          isOverLimit: isOverLimit
        )
      }
    }
  }
}

private var chatSendButtonTransition: AnyTransition {
  if #available(iOS 26.0, *) {
    .opacity
  } else {
    .scale(scale: 0.5, anchor: .trailing).combined(with: .opacity)
  }
}

private struct ChatCharacterCountLabel: View {
  let byteCount: Int
  let maxBytes: Int
  let isOverLimit: Bool

  var body: some View {
    Text("\(byteCount)/\(maxBytes)")
      .font(.caption2)
      .monospacedDigit()
      .foregroundStyle(isOverLimit ? .red : .secondary)
      .accessibilityLabel(L10n.Chats.Chats.Input.characterCount(byteCount, maxBytes))
  }
}

private struct ChatSendButton: View {
  let onSend: () -> Void

  var body: some View {
    Button(action: onSend) {
      Image(systemName: "arrow.up")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: ChatInputMetrics.controlHeight, height: ChatInputMetrics.controlHeight)
        .sendButtonBackground()
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(L10n.Chats.Chats.Input.sendMessage)
    .accessibilityHint(L10n.Chats.Chats.Input.tapToSend)
  }
}

// MARK: - Platform-Conditional Styling

private extension View {
  @ViewBuilder
  func sendButtonBackground() -> some View {
    if #available(iOS 26.0, *) {
      glassEffect(.regular.tint(.blue), in: .circle)
    } else {
      background(Color.blue, in: Circle())
    }
  }
}

extension View {
  @ViewBuilder
  func textFieldBackground() -> some View {
    if #available(iOS 26.0, *) {
      // Keep the field glass non-interactive so its window-level flex gesture does not cancel
      // taps on the overlapping share menu.
      glassEffect(
        .regular,
        in: .rect(cornerRadius: ChatInputMetrics.fieldCornerRadius)
      )
    } else {
      // Without the glass capsule the field would read as one fill on the bar's fill, so its edge
      // carries the affordance. A clear centre keeps it legible against any theme canvas.
      overlay {
        RoundedRectangle(cornerRadius: ChatInputMetrics.fieldCornerRadius)
          .strokeBorder(Color(.separator), lineWidth: ChatInputMetrics.fieldBorderWidth)
      }
    }
  }

  @ViewBuilder
  func inputBarBackground(themedCanvas: Color?) -> some View {
    if let fill = ChatInputBarChrome.opaqueFill(themedCanvas: themedCanvas) {
      background(fill)
    } else {
      self
    }
  }
}

// MARK: - Preview

private struct ChatInputBarPreviewHost: View {
  @State private var plainText = ""
  @State private var leadingText = ""

  var body: some View {
    VStack(spacing: 24) {
      ChatInputBar(
        text: $plainText,
        focusRequest: 0,
        placeholder: "No leading accessory",
        maxBytes: 140,
        isEncrypted: true
      ) { _ in }

      ChatInputBar(
        text: $leadingText,
        focusRequest: 0,
        placeholder: "With leading accessory",
        maxBytes: 140,
        isEncrypted: false,
        leading: { Image(systemName: "plus") }
      ) { _ in }
    }
  }
}

#Preview {
  ChatInputBarPreviewHost()
}
