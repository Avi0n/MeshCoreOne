import MC1Services
import SwiftUI

private enum QuickReplyEditorMetrics {
  static let chipSpacing: CGFloat = 8
  static let chipVerticalPadding: CGFloat = 6
  static let chipHorizontalPadding: CGFloat = 11
  static let groupDividerHeight: CGFloat = 18
}

struct QuickReplyEditorSheet: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  private let kind: QuickReplyTemplateKind
  private let editingTemplateID: UUID?
  @State private var editorText: String
  @State private var parsedSegments: [QuickReplySegment]
  @State private var editorProxy = QuickReplyEditorProxy()

  init(kind: QuickReplyTemplateKind, template: QuickReplyTemplate?) {
    self.kind = kind
    editingTemplateID = template?.id
    let initialText = template.map { QuickReplyTextCodec.formatForEditor($0.segments) } ?? ""
    _editorText = State(initialValue: initialText)
    let allowedTokens = QuickReplyToken.availableTokens(for: kind)
    _parsedSegments = State(initialValue: QuickReplyTextCodec.parse(initialText, allowedTokens: allowedTokens))
  }

  private var draftTemplate: QuickReplyTemplate {
    QuickReplyTemplate(
      id: editingTemplateID ?? UUID(),
      kind: kind,
      segments: parsedSegments
    )
  }

  private var canSave: Bool {
    !draftTemplate.isEmpty
  }

  private var previewSample: String? {
    let draft = draftTemplate
    guard draft.hasContextTokens, !draft.isEmpty else {
      return nil
    }
    return QuickReplyResolver.resolve(
      draft,
      context: QuickReplyDisplay.sampleContext(for: kind),
      format: appState.quickRepliesStore.pathFormat
    )
  }

  private var navigationTitle: String {
    switch (kind, editingTemplateID == nil) {
    case (.messageReply, true):
      L10n.Settings.QuickReplies.Editor.newTitle
    case (.messageReply, false):
      L10n.Settings.QuickReplies.Editor.editTitle
    case (.quickMessage, true):
      L10n.Settings.QuickReplies.Editor.newQuickMessageTitle
    case (.quickMessage, false):
      L10n.Settings.QuickReplies.Editor.editQuickMessageTitle
    }
  }

  private var placeholderText: String {
    switch kind {
    case .messageReply: L10n.Settings.QuickReplies.Editor.placeholder
    case .quickMessage: L10n.Settings.QuickReplies.Editor.quickMessagePlaceholder
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          QuickReplyEditorTextView(
            text: $editorText,
            placeholder: placeholderText,
            autoFocus: editingTemplateID == nil,
            proxy: editorProxy
          )
          .overlay(alignment: .topLeading) {
            if editorText.isEmpty {
              Text(placeholderText)
                .font(.body)
                .foregroundStyle(Color(uiColor: .placeholderText))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
          }

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: QuickReplyEditorMetrics.chipSpacing) {
              let groups = QuickReplyDisplay.tokenGroups(for: kind)
              ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                  Divider()
                    .frame(height: QuickReplyEditorMetrics.groupDividerHeight)
                }
                ForEach(group, id: \.self) { token in
                  tokenChipButton(token)
                }
              }
            }
            .padding(.vertical, 2)
          }
          .accessibilityElement(children: .contain)
          .accessibilityLabel(L10n.Settings.QuickReplies.Editor.insertVariable)
        } header: {
          Text(L10n.Settings.QuickReplies.Editor.messageHeader)
        } footer: {
          if let previewSample {
            Text(L10n.Settings.QuickReplies.Editor.previewSample(previewSample))
          }
        }
        .themedRowBackground(theme)

        if let existingID = editingTemplateID {
          Section {
            Button(
              kind == .messageReply
                ? L10n.Settings.QuickReplies.Editor.deleteReplyButton
                : L10n.Settings.QuickReplies.Editor.deleteQuickMessageButton,
              role: .destructive
            ) {
              appState.quickRepliesStore.delete(id: existingID)
              dismiss()
            }
          }
          .themedRowBackground(theme)
        }
      }
      .themedCanvas(theme)
      .navigationTitle(navigationTitle)
      .navigationBarTitleDisplayMode(.inline)
      .onChange(of: editorText) { _, newValue in
        parsedSegments = QuickReplyTextCodec.parse(
          newValue,
          allowedTokens: QuickReplyToken.availableTokens(for: kind)
        )
      }
      .toolbar {
        if #available(iOS 26, *) {
          ToolbarItem(placement: .cancellationAction) {
            Button(role: .cancel) {
              dismiss()
            }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(role: .confirm) {
              save()
            }
            .disabled(!canSave)
          }
        } else {
          ToolbarItem(placement: .cancellationAction) {
            Button(L10n.Localizable.Common.cancel) {
              dismiss()
            }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(L10n.Localizable.Common.save) {
              save()
            }
            .disabled(!canSave)
          }
        }
      }
    }
    .presentationDetents([.large])
    .presentationSizing(.page)
  }

  private func tokenChipButton(_ token: QuickReplyToken) -> some View {
    Button {
      insertToken(token)
    } label: {
      Text(token.displayName)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, QuickReplyEditorMetrics.chipHorizontalPadding)
        .padding(.vertical, QuickReplyEditorMetrics.chipVerticalPadding)
        .background(Color(.secondarySystemFill), in: Capsule())
    }
    .buttonStyle(.plain)
  }

  private func insertToken(_ token: QuickReplyToken) {
    if let updated = editorProxy.insertText(token.placeholder) {
      if editorText != updated {
        editorText = updated
      }
    } else {
      editorText += token.placeholder
    }
  }

  private func save() {
    let finalText = editorProxy.commitPendingInput() ?? editorText
    if editorText != finalText {
      editorText = finalText
    }
    let segments = QuickReplyTextCodec.parse(
      finalText,
      allowedTokens: QuickReplyToken.availableTokens(for: kind)
    )
    let template = QuickReplyTemplate(
      id: editingTemplateID ?? UUID(),
      kind: kind,
      segments: segments
    )
    guard !template.isEmpty else { return }
    if editingTemplateID != nil {
      appState.quickRepliesStore.update(template)
    } else {
      appState.quickRepliesStore.add(template)
    }
    dismiss()
  }
}
