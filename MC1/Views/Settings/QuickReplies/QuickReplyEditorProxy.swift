import UIKit

@MainActor
final class QuickReplyEditorProxy {
  weak var textView: UITextView?

  func insertText(_ text: String) -> String? {
    guard let textView else { return nil }
    if textView.markedTextRange != nil {
      textView.unmarkText()
    }
    textView.insertText(text)
    return textView.text ?? ""
  }

  func commitPendingInput() -> String? {
    guard let textView else { return nil }
    if textView.isFirstResponder {
      textView.inputDelegate?.selectionWillChange(textView)
      textView.inputDelegate?.selectionDidChange(textView)
      textView.unmarkText()
    }
    return textView.text ?? ""
  }
}
