import SwiftUI

private enum FindBarMetrics {
  static let controlSpacing: CGFloat = 8
  static let iconPaddingLeading: CGFloat = 12
  static let fieldHorizontalPadding: CGFloat = 10
  static let progressScale: CGFloat = 0.75
  static let minimumTouchTarget: CGFloat = 36
}

struct ChatSearchFindBar: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  @Bindable var searchState: ChatSearchState
  @FocusState private var isFieldFocused: Bool

  private var usesOpaqueChrome: Bool {
    ChatBottomChrome<EmptyView>.usesOpaqueChrome(
      reduceTransparency: reduceTransparency,
      contrast: colorSchemeContrast
    )
  }

  var body: some View {
    LiquidGlassContainer(spacing: ChatInputMetrics.glassContainerSpacing) {
      VStack(alignment: .leading, spacing: ChatInputMetrics.headerSpacing) {
        if let caption = statusCaption {
          Text(caption)
            .font(.caption.weight(.medium))
            .foregroundStyle(searchState.inlineErrorMessage != nil ? .red : .secondary)
            .padding(.horizontal, 4)
        }

        if dynamicTypeSize.isAccessibilitySize {
          accessibilityLayout
        } else {
          standardLayout
        }
      }
    }
    .padding(.horizontal)
    .padding(.vertical, ChatInputMetrics.verticalPadding)
    .overlay(alignment: .top) {
      if usesOpaqueChrome {
        Divider()
      }
    }
    .onAppear {
      isFieldFocused = true
    }
  }

  private var statusCaption: String? {
    if let error = searchState.inlineErrorMessage {
      return error
    }
    if searchState.isDisconnectedRoom {
      return L10n.Chats.Chats.Search.savedMessagesNotice
    }
    return nil
  }

  private var standardLayout: some View {
    HStack(spacing: FindBarMetrics.controlSpacing) {
      searchField
      counterView
      actionButtons
    }
  }

  private var accessibilityLayout: some View {
    VStack(alignment: .leading, spacing: ChatInputMetrics.headerSpacing) {
      searchField
      HStack(spacing: FindBarMetrics.controlSpacing) {
        counterView
        Spacer()
        actionButtons
      }
    }
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)

      TextField(
        L10n.Chats.Chats.Search.inConversation(searchState.scopeTitle),
        text: Binding(
          get: { searchState.queryText },
          set: { searchState.updateQuery($0) }
        )
      )
      .focused($isFieldFocused)
      .submitLabel(.search)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .onSubmit {
        searchState.stepOlder()
      }

      if !searchState.queryText.isEmpty {
        Button {
          searchState.updateQuery("")
          isFieldFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Chats.Chats.Search.clear)
      }
    }
    .padding(.leading, FindBarMetrics.iconPaddingLeading)
    .padding(.trailing, FindBarMetrics.fieldHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: ChatInputMetrics.controlHeight)
    .textFieldBackground()
  }

  @ViewBuilder
  private var counterView: some View {
    if searchState.isSearching || searchState.isJumping {
      ProgressView()
        .scaleEffect(FindBarMetrics.progressScale)
        .frame(minWidth: FindBarMetrics.minimumTouchTarget)
    } else if !searchState.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if let index = searchState.currentHitIndex, !searchState.hits.isEmpty {
        let label = dynamicTypeSize.isAccessibilitySize
          ? L10n.Chats.Chats.Search.matchPositionCompact(index + 1, searchState.hits.count)
          : L10n.Chats.Chats.Search.matchPosition(index + 1, searchState.hits.count)
        Text(label)
          .font(.footnote)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .accessibilityLabel(L10n.Chats.Chats.Search.matchPosition(index + 1, searchState.hits.count))
      } else if searchState.hits.isEmpty {
        Text(L10n.Chats.Chats.Search.noMatches)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
  }

  private var actionButtons: some View {
    HStack(spacing: 4) {
      stepButton(
        systemImage: "chevron.up",
        label: L10n.Chats.Chats.Search.previousMatch,
        disabled: !searchState.canStepOlder,
        action: { searchState.stepOlder() }
      )
      .keyboardShortcut("g", modifiers: [.command, .shift])

      stepButton(
        systemImage: "chevron.down",
        label: L10n.Chats.Chats.Search.nextMatch,
        disabled: !searchState.canStepNewer,
        action: { searchState.stepNewer() }
      )
      .keyboardShortcut("g", modifiers: .command)

      stepButton(
        systemImage: "list.bullet",
        label: L10n.Chats.Chats.Search.showResultsList,
        disabled: searchState.hits.isEmpty,
        action: {
          isFieldFocused = false
          searchState.isShowingResultsSheet = true
        }
      )

      stepButton(
        systemImage: "xmark",
        label: L10n.Chats.Chats.Common.done,
        disabled: false,
        action: {
          isFieldFocused = false
          searchState.dismiss()
        }
      )
      .keyboardShortcut(.escape, modifiers: [])
    }
  }

  private func stepButton(
    systemImage: String,
    label: String,
    disabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: 14, weight: .semibold))
        .frame(width: ChatInputMetrics.controlHeight, height: ChatInputMetrics.controlHeight)
        .liquidGlassInteractive(in: .circle)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.4 : 1)
    .accessibilityLabel(label)
  }
}
