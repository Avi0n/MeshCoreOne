import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@MainActor
@Suite("QuickRepliesStore")
struct QuickRepliesStoreTests {
  private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "test.\(UUID().uuidString)")!
  }

  @Test
  func `fresh install serves defaults in memory without writing to UserDefaults`() {
    let defaults = freshDefaults()
    let store = QuickRepliesStore(defaults: defaults)

    #expect(store.templates == QuickRepliesPreferences.defaultTemplates)
    #expect(store.pathFormat == .default)
    #expect(store.pathFormat.uppercaseHex)
    #expect(store.messageReplyTemplates.count == 3)
    #expect(store.standaloneTemplates.map(\.plainText) == ["test"])
    #expect(store.standaloneTokens.isEmpty)
    #expect(defaults.object(forKey: AppStorageKey.quickRepliesPreferences.rawValue) == nil)
  }

  @Test
  func `mutations persist, update cached derived lists, and survive re-init`() {
    let defaults = freshDefaults()
    let store = QuickRepliesStore(defaults: defaults)

    let customReply = QuickReplyTemplate(kind: .messageReply, segments: [.text("copy "), .token(.snr)])
    let plainReply = QuickReplyTemplate(kind: .messageReply, segments: [.text("roger")])
    let customStandalone = QuickReplyTemplate(kind: .quickMessage, segments: [.text("net check "), .token(.time)])
    store.add(customReply)
    store.add(plainReply)
    store.add(customStandalone)
    store.updatePathFormat {
      $0.separator = .arrow
      $0.uppercaseHex = false
    }

    #expect(store.messageReplyTemplates.contains(customReply))
    #expect(store.messageReplyTemplates.contains(plainReply))
    #expect(!store.standaloneTemplates.contains(plainReply))
    #expect(store.standaloneTemplates.contains(customStandalone))
    #expect(store.standaloneTokens.contains(.time))

    let reloaded = QuickRepliesStore(defaults: defaults)
    #expect(reloaded.templates == store.templates)
    #expect(reloaded.pathFormat.separator == .arrow)
    #expect(!reloaded.pathFormat.uppercaseHex)
    #expect(reloaded.messageReplyTemplates.contains(plainReply))
    #expect(reloaded.standaloneTemplates.contains(customStandalone))
    #expect(reloaded.standaloneTokens.contains(.time))
  }

  @Test
  func `restoreDefaults persists explicit defaults and resists subsequent backup overwrite`() {
    let defaults = freshDefaults()
    let store = QuickRepliesStore(defaults: defaults)
    store.add(QuickReplyTemplate(segments: [.text("custom")]))
    store.restoreDefaults()

    #expect(store.templates == QuickRepliesPreferences.defaultTemplates)
    #expect(store.pathFormat == .default)
    #expect(defaults.object(forKey: AppStorageKey.quickRepliesPreferences.rawValue) != nil)

    var backup = BackupUserDefaults()
    backup.quickRepliesPreferences = QuickRepliesPreferences(
      templates: [QuickReplyTemplate(segments: [.text("stale")])],
      pathFormat: QuickReplyPathFormat(separator: .space, uppercaseHex: false, zeroHopStyle: .zeroHop)
    )
    let setKeys = backup.restore(to: defaults)
    #expect(!setKeys.contains(AppStorageKey.quickRepliesPreferences.rawValue))

    store.refreshFromUserDefaults()
    #expect(store.templates == QuickRepliesPreferences.defaultTemplates)
    #expect(store.pathFormat == .default)
  }

  @Test
  func `refreshFromUserDefaults reloads externally restored backup preferences`() {
    let defaults = freshDefaults()
    let store = QuickRepliesStore(defaults: defaults)

    let restored = QuickRepliesPreferences(
      templates: [QuickReplyTemplate(segments: [.text("roger "), .token(.path)])],
      pathFormat: QuickReplyPathFormat(separator: .space, uppercaseHex: false, zeroHopStyle: .zeroHop)
    )
    var backup = BackupUserDefaults()
    backup.quickRepliesPreferences = restored
    let setKeys = backup.restore(to: defaults)
    #expect(setKeys.contains(AppStorageKey.quickRepliesPreferences.rawValue))

    store.refreshFromUserDefaults()
    #expect(store.templates == restored.templates)
    #expect(store.pathFormat == restored.pathFormat)
  }

  @Test
  func `reordering within message replies preserves standalone order`() {
    let defaults = freshDefaults()
    let store = QuickRepliesStore(defaults: defaults)
    let initialStandalone = store.standaloneTemplates

    store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3, kind: .messageReply)

    #expect(store.messageReplyTemplates.first == QuickRepliesPreferences.defaultTemplates[1])
    #expect(store.messageReplyTemplates.last == QuickRepliesPreferences.defaultTemplates[0])
    #expect(store.standaloneTemplates == initialStandalone)
  }
}
