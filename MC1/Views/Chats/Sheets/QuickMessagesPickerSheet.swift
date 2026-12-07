import MC1Services
import SwiftUI
import UIKit

private enum QuickMessagesPickerLayout {
  static let searchThreshold = 6
  static let rowLineLimit = 3
  static let unavailableSubtitleSpacing: CGFloat = 3
}

struct QuickMessagesPickerSheet: View {
  private enum ActiveSheet: Identifiable {
    case newEditor
    case manageSettings

    var id: Self {
      self
    }
  }

  struct PickerItem: Identifiable, Equatable {
    let id: UUID
    let template: QuickReplyTemplate
    let resolution: QuickReplyResolver.Resolution
    let searchableText: String
  }

  let effectiveRegionName: String?
  let onInsert: (String) -> Void

  init(
    effectiveRegionName: String? = nil,
    onInsert: @escaping (String) -> Void
  ) {
    self.effectiveRegionName = effectiveRegionName
    self.onInsert = onInsert
  }

  @Environment(\.appState) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.appTheme) private var theme

  @State private var searchText = ""
  @State private var activeSheet: ActiveSheet?

  nonisolated static func showsSearch(itemCount: Int) -> Bool {
    itemCount >= QuickMessagesPickerLayout.searchThreshold
  }

  nonisolated static func buildItems(
    templates: [QuickReplyTemplate],
    context: QuickReplyContext,
    format: QuickReplyPathFormat
  ) -> [PickerItem] {
    templates.compactMap { template in
      let resolution = QuickReplyResolver.resolveDetailed(template, context: context, format: format)
      if case .unavailable(nil) = resolution {
        return nil
      }
      let searchableText: String = switch resolution {
      case let .resolved(text):
        text
      case .unavailable:
        QuickReplyTextCodec.formatForEditor(template.segments)
      }
      return PickerItem(
        id: template.id,
        template: template,
        resolution: resolution,
        searchableText: searchableText
      )
    }
  }

  nonisolated static func filteredItems(_ items: [PickerItem], query: String) -> [PickerItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return items }
    return items.filter { $0.searchableText.localizedCaseInsensitiveContains(trimmed) }
  }

  private var templates: [QuickReplyTemplate] {
    appState.quickRepliesStore.standaloneTemplates
  }

  private var showsSearch: Bool {
    Self.showsSearch(itemCount: templates.count)
  }

  private var shouldRequestLocation: Bool {
    appState.quickRepliesStore.standaloneTokens.contains(where: \.requiresLocation)
      && appState.locationService.isAuthorized
      && appState.locationService.currentLocation == nil
  }

  var body: some View {
    NavigationStack {
      Group {
        if templates.isEmpty {
          ContentUnavailableView {
            Label(L10n.Chats.Chats.QuickReply.emptyTitle, systemImage: "text.bubble")
          } description: {
            Text(L10n.Chats.Chats.QuickReply.emptyDescription)
          } actions: {
            Button(L10n.Chats.Chats.QuickReply.newQuickMessageButton) {
              activeSheet = .newEditor
            }
            .buttonStyle(.borderedProminent)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .themedCanvas(theme)
        } else {
          QuickMessagesPickerContentView(
            templates: templates,
            requiredTokens: appState.quickRepliesStore.standaloneTokens,
            pathFormat: appState.quickRepliesStore.pathFormat,
            effectiveRegionName: effectiveRegionName,
            searchText: searchText,
            onInsert: { text in
              onInsert(text)
              UIAccessibility.post(
                notification: .announcement,
                argument: L10n.Chats.Chats.QuickReply.insertedAnnouncement
              )
              dismiss()
            }
          )
        }
      }
      .navigationTitle(L10n.Chats.Chats.QuickReply.quickMessagesTitle)
      .navigationBarTitleDisplayMode(.inline)
      .conditionalSearchable(
        enabled: showsSearch,
        text: $searchText,
        prompt: L10n.Chats.Chats.QuickReply.searchPrompt
      )
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if #available(iOS 26, *) {
            Button(role: .close) {
              dismiss()
            }
          } else {
            Button(L10n.Chats.Chats.Common.cancel) {
              dismiss()
            }
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button(L10n.Chats.Chats.QuickReply.manageAction) {
            activeSheet = .manageSettings
          }
        }
      }
      .onChange(of: showsSearch) { _, enabled in
        if !enabled {
          searchText = ""
        }
      }
      .task(id: shouldRequestLocation) {
        if shouldRequestLocation {
          appState.locationService.requestLocation()
        }
      }
      .sheet(item: $activeSheet) { sheet in
        switch sheet {
        case .newEditor:
          QuickReplyEditorSheet(kind: .quickMessage, template: nil)
        case .manageSettings:
          QuickRepliesSettingsSheet()
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .presentationContentInteraction(.scrolls)
  }
}

private struct QuickMessagesPickerContentView: View {
  let templates: [QuickReplyTemplate]
  let requiredTokens: Set<QuickReplyToken>
  let pathFormat: QuickReplyPathFormat
  let effectiveRegionName: String?
  let searchText: String
  let onInsert: (String) -> Void

  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  private var needsClock: Bool {
    requiredTokens.contains(where: \.usesCurrentTime)
  }

  var body: some View {
    TimelineView(ForegroundMinuteSchedule(isPaused: !needsClock || scenePhase == .background)) { timeline in
      let context = QuickReplyContext.makeStandalone(
        appState: appState,
        effectiveRegionName: effectiveRegionName,
        requiredTokens: requiredTokens,
        now: timeline.date
      )
      let items = QuickMessagesPickerSheet.buildItems(
        templates: templates,
        context: context,
        format: pathFormat
      )
      let filtered = QuickMessagesPickerSheet.filteredItems(items, query: searchText)
      let isRequestingLocation = requiredTokens.contains(where: \.requiresLocation)
        && appState.locationService.isRequestingLocation

      Group {
        if filtered.isEmpty {
          ContentUnavailableView.search(text: searchText)
            .themedCanvas(theme)
        } else {
          List {
            Section {
              ForEach(filtered) { item in
                pickerRow(
                  item,
                  hasConnectedRadio: context.hasConnectedRadio,
                  isRequestingLocation: isRequestingLocation
                )
              }
            }
            .themedRowBackground(theme)
          }
          .listStyle(.insetGrouped)
          .themedCanvas(theme)
        }
      }
    }
  }

  @ViewBuilder
  private func pickerRow(
    _ item: QuickMessagesPickerSheet.PickerItem,
    hasConnectedRadio: Bool,
    isRequestingLocation: Bool
  ) -> some View {
    switch item.resolution {
    case let .resolved(text):
      Button {
        onInsert(text)
      } label: {
        Text(text)
          .font(.body)
          .foregroundStyle(.primary)
          .lineLimit(QuickMessagesPickerLayout.rowLineLimit)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)

    case let .unavailable(missingToken):
      VStack(alignment: .leading, spacing: QuickMessagesPickerLayout.unavailableSubtitleSpacing) {
        Text(QuickReplyDisplay.attributedTemplate(
          item.template.segments,
          tokenForeground: .secondary,
          tokenBackground: Color(.tertiarySystemFill)
        ))
        .font(.body)
        .foregroundStyle(.secondary)
        .lineLimit(QuickMessagesPickerLayout.rowLineLimit)

        Text(QuickReplyDisplay.unavailableReasonText(
          for: missingToken,
          hasConnectedRadio: hasConnectedRadio,
          isRequestingLocation: isRequestingLocation
        ))
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .disabled(true)
    }
  }
}

private extension View {
  @ViewBuilder
  func conditionalSearchable(enabled: Bool, text: Binding<String>, prompt: String) -> some View {
    if enabled {
      searchable(text: text, prompt: prompt)
    } else {
      self
    }
  }
}
