import SwiftUI
import UIKit

struct QuickReplyEditorTextView: UIViewRepresentable {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Binding var text: String
  let placeholder: String
  let autoFocus: Bool
  let proxy: QuickReplyEditorProxy

  func makeUIView(context: Context) -> UITextView {
    let textView = UITextView(usingTextLayoutManager: false)
    textView.delegate = context.coordinator
    textView.font = UIFont.preferredFont(forTextStyle: .body)
    textView.adjustsFontForContentSizeCategory = true
    textView.textColor = .label
    textView.backgroundColor = .clear
    textView.isScrollEnabled = false
    textView.textContainerInset = .zero
    textView.textContainer.lineFragmentPadding = 0
    textView.autocorrectionType = .yes
    textView.inlinePredictionType = .default
    textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
    textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    textView.text = text
    textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    textView.accessibilityLabel = L10n.Settings.QuickReplies.Editor.messageHeader
    textView.accessibilityHint = text.isEmpty ? placeholder : nil
    proxy.textView = textView
    return textView
  }

  func updateUIView(_ textView: UITextView, context: Context) {
    context.coordinator.parent = self
    proxy.textView = textView

    if context.coordinator.lastDynamicTypeSize != dynamicTypeSize {
      context.coordinator.lastDynamicTypeSize = dynamicTypeSize
      textView.invalidateIntrinsicContentSize()
    }

    if textView.markedTextRange == nil, textView.text != text {
      textView.text = text
    }
    textView.accessibilityHint = text.isEmpty ? placeholder : nil

    if autoFocus, !context.coordinator.didRequestInitialFocus {
      context.coordinator.didRequestInitialFocus = true
      if !textView.isFirstResponder {
        Task { @MainActor in
          guard textView.window != nil else { return }
          textView.becomeFirstResponder()
        }
      }
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    let minHeight = ceil((uiView.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight)
    if let width = proposal.width, width.isFinite, width > 0 {
      let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: width, height: max(ceil(fitted.height), minHeight))
    }
    return CGSize(width: 0, height: minHeight)
  }

  static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
    if coordinator.parent.proxy.textView === uiView {
      coordinator.parent.proxy.textView = nil
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  @MainActor
  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: QuickReplyEditorTextView
    var didRequestInitialFocus = false
    var lastDynamicTypeSize: DynamicTypeSize?

    init(_ parent: QuickReplyEditorTextView) {
      self.parent = parent
    }

    func textViewDidChange(_ textView: UITextView) {
      let updated = textView.text ?? ""
      if parent.text != updated {
        parent.text = updated
      }
    }
  }
}
