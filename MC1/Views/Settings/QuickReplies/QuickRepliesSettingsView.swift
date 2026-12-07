import MC1Services
import SwiftUI

struct QuickRepliesSettingsView: View {
  private enum EditorTarget: Identifiable {
    case create(QuickReplyTemplateKind)
    case edit(QuickReplyTemplate)

    var id: String {
      switch self {
      case let .create(kind): "create-\(kind.rawValue)"
      case let .edit(template): template.id.uuidString
      }
    }
  }

  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.editMode) private var editMode

  @State private var editorTarget: EditorTarget?
  @State private var showingRestoreConfirmation = false

  private var store: QuickRepliesStore {
    appState.quickRepliesStore
  }

  private var isEditing: Bool {
    editMode?.wrappedValue.isEditing == true
  }

  private var separatorBinding: Binding<QuickReplyPathSeparator> {
    Binding(
      get: { store.pathFormat.separator },
      set: { newValue in store.updatePathFormat { $0.separator = newValue } }
    )
  }

  private var uppercaseHexBinding: Binding<Bool> {
    Binding(
      get: { store.pathFormat.uppercaseHex },
      set: { newValue in store.updatePathFormat { $0.uppercaseHex = newValue } }
    )
  }

  private var zeroHopBinding: Binding<QuickReplyZeroHopStyle> {
    Binding(
      get: { store.pathFormat.zeroHopStyle },
      set: { newValue in store.updatePathFormat { $0.zeroHopStyle = newValue } }
    )
  }

  var body: some View {
    List {
      Section {
        ForEach(store.messageReplyTemplates) { template in
          templateRow(for: template)
        }
        .onDelete { offsets in
          deleteTemplates(at: offsets, from: store.messageReplyTemplates)
        }
        .onMove { from, to in
          store.move(fromOffsets: from, toOffset: to, kind: .messageReply)
        }

        if !isEditing {
          addButtonRow(
            title: L10n.Settings.QuickReplies.MessageReplies.addButton,
            kind: .messageReply
          )
        }
      } header: {
        Text(L10n.Settings.QuickReplies.MessageReplies.header)
      } footer: {
        Text(L10n.Settings.QuickReplies.MessageReplies.footer)
      }
      .themedRowBackground(theme)

      Section {
        ForEach(store.standaloneTemplates) { template in
          templateRow(for: template)
        }
        .onDelete { offsets in
          deleteTemplates(at: offsets, from: store.standaloneTemplates)
        }
        .onMove { from, to in
          store.move(fromOffsets: from, toOffset: to, kind: .quickMessage)
        }

        if !isEditing {
          addButtonRow(
            title: L10n.Settings.QuickReplies.QuickMessages.addButton,
            kind: .quickMessage
          )
        }
      } header: {
        Text(L10n.Settings.QuickReplies.QuickMessages.header)
      } footer: {
        Text(L10n.Settings.QuickReplies.QuickMessages.footer)
      }
      .themedRowBackground(theme)

      Section {
        Picker(L10n.Settings.QuickReplies.PathFormat.Separator.label, selection: separatorBinding) {
          Text(separatorOptionLabel(L10n.Settings.QuickReplies.PathFormat.Separator.comma)).tag(QuickReplyPathSeparator.comma)
          Text(separatorOptionLabel(L10n.Settings.QuickReplies.PathFormat.Separator.arrow)).tag(QuickReplyPathSeparator.arrow)
          Text(separatorOptionLabel(L10n.Settings.QuickReplies.PathFormat.Separator.space)).tag(QuickReplyPathSeparator.space)
        }

        Toggle(L10n.Settings.QuickReplies.PathFormat.uppercaseHex, isOn: uppercaseHexBinding)

        Picker(L10n.Settings.QuickReplies.PathFormat.ZeroHop.label, selection: zeroHopBinding) {
          Text(L10n.Settings.QuickReplies.PathFormat.ZeroHop.direct).tag(QuickReplyZeroHopStyle.direct)
          Text(L10n.Settings.QuickReplies.PathFormat.ZeroHop.zeroHop).tag(QuickReplyZeroHopStyle.zeroHop)
        }
      } header: {
        Text(L10n.Settings.QuickReplies.PathFormat.header)
      } footer: {
        Text(L10n.Settings.QuickReplies.PathFormat.footer)
      }
      .themedRowBackground(theme)

      Section {
        Button(L10n.Settings.QuickReplies.RestoreDefaults.button) {
          showingRestoreConfirmation = true
        }
        .confirmationDialog(
          L10n.Settings.QuickReplies.RestoreDefaults.title,
          isPresented: $showingRestoreConfirmation,
          titleVisibility: .visible
        ) {
          Button(L10n.Settings.QuickReplies.RestoreDefaults.confirm, role: .destructive) {
            store.restoreDefaults()
          }
        } message: {
          Text(L10n.Settings.QuickReplies.RestoreDefaults.message)
        }
      }
      .themedRowBackground(theme)
    }
    .themedCanvas(theme)
    .navigationTitle(L10n.Settings.QuickReplies.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !store.templates.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          EditButton()
        }
      }
    }
    .sheet(item: $editorTarget) { target in
      switch target {
      case let .create(kind):
        QuickReplyEditorSheet(kind: kind, template: nil)
      case let .edit(template):
        QuickReplyEditorSheet(kind: template.kind, template: template)
      }
    }
  }

  private func addButtonRow(title: String, kind: QuickReplyTemplateKind) -> some View {
    Button {
      editorTarget = .create(kind)
    } label: {
      Label(title, systemImage: "plus.circle.fill")
    }
  }

  private func templateRow(for template: QuickReplyTemplate) -> some View {
    Button {
      editorTarget = .edit(template)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(QuickReplyDisplay.attributedTemplate(template.segments))
          .foregroundStyle(.primary)

        if template.hasContextTokens,
           let sample = QuickReplyResolver.resolve(
             template,
             context: QuickReplyDisplay.sampleContext(for: template.kind),
             format: store.pathFormat
           ) {
          Text(sample)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }

  private func separatorOptionLabel(_ label: String) -> String {
    store.pathFormat.uppercaseHex ? label : label.lowercased()
  }

  private func deleteTemplates(at offsets: IndexSet, from group: [QuickReplyTemplate]) {
    for index in offsets {
      guard group.indices.contains(index) else { continue }
      store.delete(id: group[index].id)
    }
  }
}
