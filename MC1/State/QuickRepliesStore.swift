import Foundation
import MC1Services
import SwiftUI

@Observable
@MainActor
final class QuickRepliesStore {
  private(set) var templates: [QuickReplyTemplate]
  private(set) var pathFormat: QuickReplyPathFormat
  private(set) var messageReplyTemplates: [QuickReplyTemplate] = []
  private(set) var standaloneTemplates: [QuickReplyTemplate] = []
  private(set) var messageReplyTokens: Set<QuickReplyToken> = []
  private(set) var standaloneTokens: Set<QuickReplyToken> = []

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    templates = []
    pathFormat = .default
    loadPreferences()
  }

  func add(_ template: QuickReplyTemplate) {
    guard !template.isEmpty else { return }
    templates.append(template)
    commitChanges()
  }

  func update(_ template: QuickReplyTemplate) {
    guard !template.isEmpty else { return }
    guard let index = templates.firstIndex(where: { $0.id == template.id }) else {
      add(template)
      return
    }
    templates[index] = template
    commitChanges()
  }

  func delete(id: UUID) {
    let previousCount = templates.count
    templates.removeAll { $0.id == id }
    guard templates.count != previousCount else { return }
    commitChanges()
  }

  func move(fromOffsets: IndexSet, toOffset: Int, kind: QuickReplyTemplateKind) {
    var group = switch kind {
    case .messageReply: messageReplyTemplates
    case .quickMessage: standaloneTemplates
    }
    group.move(fromOffsets: fromOffsets, toOffset: toOffset)
    var iterator = group.makeIterator()
    templates = templates.map { template in
      template.kind == kind ? (iterator.next() ?? template) : template
    }
    commitChanges()
  }

  func updatePathFormat(_ transform: (inout QuickReplyPathFormat) -> Void) {
    var updated = pathFormat
    transform(&updated)
    guard updated != pathFormat else { return }
    pathFormat = updated
    commitChanges()
  }

  /// Persists explicit `.default` rather than deleting the key so a subsequent
  /// backup import does not overwrite an intentional user reset.
  func restoreDefaults() {
    templates = QuickRepliesPreferences.default.templates
    pathFormat = QuickRepliesPreferences.default.pathFormat
    commitChanges()
  }

  func refreshFromUserDefaults() {
    loadPreferences()
  }

  private func loadPreferences() {
    let loaded = BackupUserDefaults.loadQuickRepliesPreferences(from: defaults)
    let migrated = (loaded ?? .default).replacingUnmodifiedAckSignalTemplate()
    templates = migrated.templates
    pathFormat = migrated.pathFormat
    if let loaded, migrated != loaded {
      commitChanges()
    } else {
      rebuildDerivedLists()
    }
  }

  private func commitChanges() {
    rebuildDerivedLists()
    let preferences = QuickRepliesPreferences(templates: templates, pathFormat: pathFormat)
    BackupUserDefaults.persistQuickRepliesPreferences(preferences, to: defaults)
  }

  private func rebuildDerivedLists() {
    messageReplyTemplates = templates.filter { $0.kind == .messageReply }
    standaloneTemplates = templates.filter { $0.kind == .quickMessage }
    messageReplyTokens = messageReplyTemplates.reduce(into: Set<QuickReplyToken>()) { result, template in
      result.formUnion(template.tokens)
    }
    standaloneTokens = standaloneTemplates.reduce(into: Set<QuickReplyToken>()) { result, template in
      result.formUnion(template.tokens)
    }
  }
}
