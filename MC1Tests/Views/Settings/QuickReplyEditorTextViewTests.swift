@testable import MC1
import SwiftUI
import Testing
import UIKit

@Suite("QuickReplyEditorTextView", .serialized)
@MainActor
struct QuickReplyEditorTextViewTests {
  private enum Layout {
    static let windowSize = CGSize(width: 390, height: 844)
    static let waitTimeout: TimeInterval = 5
    static let pollSlice: TimeInterval = 0.05
  }

  private struct EditorHost: View {
    @State var text: String
    let autoFocus: Bool
    let proxy: QuickReplyEditorProxy
    let bumpVersion: Int
    let onTextChange: (String) -> Void

    var body: some View {
      NavigationStack {
        Form {
          Section {
            QuickReplyEditorTextView(
              text: $text,
              placeholder: "Placeholder",
              autoFocus: autoFocus,
              proxy: proxy
            )
            .id(bumpVersion == -1 ? "unreachable" : "stable")
          }
        }
      }
      .onChange(of: text) { _, newValue in
        onTextChange(newValue)
      }
    }
  }

  @MainActor
  private final class HostBox {
    var latestText: String
    let proxy = QuickReplyEditorProxy()
    let window: UIWindow
    private let controller: UIHostingController<AnyView>
    private let initialText: String
    private let autoFocus: Bool

    init(initialText: String, autoFocus: Bool) {
      latestText = initialText
      self.initialText = initialText
      self.autoFocus = autoFocus
      let controller = UIHostingController(rootView: AnyView(EmptyView()))
      let window = if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        UIWindow(windowScene: scene)
      } else {
        UIWindow(frame: CGRect(origin: .zero, size: Layout.windowSize))
      }
      self.window = window
      self.controller = controller
      render(bumpVersion: 0)
      window.rootViewController = controller
      window.frame = CGRect(origin: .zero, size: Layout.windowSize)
      controller.view.frame = window.bounds
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
    }

    func render(bumpVersion: Int) {
      let box = self
      controller.rootView = AnyView(
        EditorHost(text: initialText, autoFocus: autoFocus, proxy: proxy, bumpVersion: bumpVersion) { newValue in
          box.latestText = newValue
        }
      )
    }

    func tearDown() {
      controller.rootView = AnyView(EmptyView())
      window.layoutIfNeeded()
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
    }
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: Layout.waitTimeout)
    while Date() < deadline, !Task.isCancelled {
      if condition() { return true }
      try? await Task.sleep(for: .seconds(Layout.pollSlice))
    }
    return condition()
  }

  @Test
  func `empty auto-focused editor inserts consecutive variables at caret without crashing`() async throws {
    let host = HostBox(initialText: "", autoFocus: true)
    defer { host.tearDown() }

    try #require(await waitUntil { host.proxy.textView?.isFirstResponder == true })
    let textView = try #require(host.proxy.textView)

    let first = try #require(host.proxy.insertText("{path}"))
    #expect(first == "{path}")
    #expect(textView.selectedRange == NSRange(location: 6, length: 0))

    let second = try #require(host.proxy.insertText("{snr}"))
    #expect(second == "{path}{snr}")
    #expect(textView.selectedRange == NSRange(location: 11, length: 0))
    try #require(await waitUntil { host.latestText == "{path}{snr}" })
  }

  @Test
  func `existing unfocused template appends inserted variable at end instead of offset one`() async throws {
    let host = HostBox(initialText: "ack, {path}", autoFocus: false)
    defer { host.tearDown() }

    try #require(await waitUntil { host.proxy.textView != nil })
    let textView = try #require(host.proxy.textView)
    #expect(!textView.isFirstResponder)

    let updated = try #require(host.proxy.insertText("{snr}"))
    #expect(updated == "ack, {path}{snr}")
    try #require(await waitUntil { host.latestText == "ack, {path}{snr}" })
  }

  @Test
  func `mid-text caret insert and selected range replacement update text and caret`() async throws {
    let host = HostBox(initialText: "ack, {path}", autoFocus: true)
    defer { host.tearDown() }

    try #require(await waitUntil { host.proxy.textView?.isFirstResponder == true })
    let textView = try #require(host.proxy.textView)

    textView.selectedRange = NSRange(location: 4, length: 0)
    let afterInsert = try #require(host.proxy.insertText("{snr}"))
    #expect(afterInsert == "ack,{snr} {path}")
    #expect(textView.selectedRange == NSRange(location: 9, length: 0))

    textView.selectedRange = NSRange(location: 10, length: 6)
    let afterReplace = try #require(host.proxy.insertText("{time}"))
    #expect(afterReplace == "ack,{snr} {time}")
    #expect(textView.selectedRange == NSRange(location: 16, length: 0))
  }

  @Test
  func `emoji and Unicode Prepend prefixes insert cleanly without index errors`() async throws {
    let emojiHost = HostBox(initialText: "📡 ", autoFocus: true)
    defer { emojiHost.tearDown() }
    try #require(await waitUntil { emojiHost.proxy.textView?.isFirstResponder == true })
    let emojiResult = try #require(emojiHost.proxy.insertText("{path}"))
    #expect(emojiResult == "📡 {path}")

    let prependHost = HostBox(initialText: "\u{0600}", autoFocus: true)
    defer { prependHost.tearDown() }
    try #require(await waitUntil { prependHost.proxy.textView?.isFirstResponder == true })
    let prependResult = try #require(prependHost.proxy.insertText("{path}"))
    #expect(prependResult == "\u{0600}{path}")
  }

  @Test
  func `native undo restores text after variable insertion`() async throws {
    let host = HostBox(initialText: "ack ", autoFocus: true)
    defer { host.tearDown() }

    try #require(await waitUntil { host.proxy.textView?.isFirstResponder == true })
    let textView = try #require(host.proxy.textView)

    let inserted = try #require(host.proxy.insertText("{snr}"))
    #expect(inserted == "ack {snr}")
    let undoManager = try #require(textView.undoManager)
    #expect(undoManager.canUndo)

    undoManager.undo()
    #expect(textView.text == "ack ")
  }

  @Test
  func `active IME marked text commits before inserted variable and is not overwritten`() async throws {
    let host = HostBox(initialText: "hi ", autoFocus: true)
    defer { host.tearDown() }

    try #require(await waitUntil { host.proxy.textView?.isFirstResponder == true })
    let textView = try #require(host.proxy.textView)

    textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
    #expect(textView.markedTextRange != nil)

    host.render(bumpVersion: 1)
    try? await Task.sleep(for: .seconds(Layout.pollSlice))
    #expect(textView.text == "hi ni")
    #expect(textView.markedTextRange != nil)

    let updated = try #require(host.proxy.insertText("{path}"))
    #expect(updated == "hi ni{path}")
    #expect(textView.markedTextRange == nil)
  }

  @Test
  func `dismantle clears proxy and returns nil on insert`() async throws {
    let host = HostBox(initialText: "test", autoFocus: false)
    try #require(await waitUntil { host.proxy.textView != nil })

    host.tearDown()
    try #require(await waitUntil { host.proxy.textView == nil })
    #expect(host.proxy.insertText("{path}") == nil)
    #expect(host.proxy.commitPendingInput() == nil)
  }
}
