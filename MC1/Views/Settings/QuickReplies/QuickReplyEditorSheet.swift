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
  @State private var selection: TextSelection?
  @FocusState private var isTextFieldFocused: Bool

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
          TextField(
            placeholderText,
            text: $editorText,
            selection: $selection,
            axis: .vertical
          )
          .autocorrectionDisabled(false)
          .focused($isTextFieldFocused)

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
      .onAppear {
        if editingTemplateID == nil {
          isTextFieldFocused = true
        }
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
    let tag = token.placeholder
    let targetRange: Range<String.Index> = if let indices = selection?.indices {
      switch indices {
      case let .selection(range):
        range
      case let .multiSelection(rangeSet):
        rangeSet.ranges.first ?? editorText.endIndex..<editorText.endIndex
      @unknown default:
        editorText.endIndex..<editorText.endIndex
      }
    } else {
      editorText.endIndex..<editorText.endIndex
    }
    let offset = editorText.distance(from: editorText.startIndex, to: targetRange.lowerBound)
    editorText.replaceSubrange(targetRange, with: tag)
    let newIndex = editorText.index(editorText.startIndex, offsetBy: offset + tag.count)
    selection = TextSelection(insertionPoint: newIndex)
  }

  private func save() {
    let segments = QuickReplyTextCodec.parse(
      editorText,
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
