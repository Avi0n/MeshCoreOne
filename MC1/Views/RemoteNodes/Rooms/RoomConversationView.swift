import MC1Services
import SwiftUI
import Translation
import UIKit

/// Full room chat interface
struct RoomConversationView: View {
  @Environment(\.appState) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.appTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.locale) private var locale

  @State private var session: RemoteNodeSessionDTO
  @State private var viewModel = RoomConversationViewModel()
  @State private var chatViewModel = ChatViewModel()
  @State private var showingRoomInfo = false
  @State private var roomToAuthenticate: RemoteNodeSessionDTO?
  @State private var selectedRoomMessage: RoomMessageDTO?
  @State private var sendDMContext: SendDMContext?
  @State private var inputFocusRequest = 0
  @State private var isAtBottom = true
  @State private var unreadCount = 0
  @State private var scrollToBottomRequest = 0
  @State private var scrollToTargetRequest = 0
  @State private var scrollToTargetID: UUID?
  @State private var hasPresentedInitialRoomSnapshot = false
  @State private var searchState = ChatSearchState()
  @State private var roomDraftCache = UnicastMeshSeqBudgetCache()
  @State private var translationConfiguration: TranslationSession.Configuration?
  @State private var systemTranslationText = ""
  @State private var showSystemTranslation = false

  @AppStorage(AppStorageKey.replyWithQuote.rawValue) private var replyWithQuote = AppStorageKey.defaultReplyWithQuote
  @AppStorage(AppStorageKey.translationTargetLanguage.rawValue)
  private var translationTargetLanguage = AppStorageKey.defaultTranslationTargetLanguage
  @AppStorage(AppStorageKey.useDefaultTranslationApp.rawValue)
  private var useDefaultTranslationApp = AppStorageKey.defaultUseDefaultTranslationApp
  @AppStorage(AppStorageKey.translationOffersEnabled.rawValue)
  private var translationOffersEnabled = AppStorageKey.defaultTranslationOffersEnabled

  init(session: RemoteNodeSessionDTO) {
    _session = State(initialValue: session)
  }

  var body: some View {
    makeMessagesView()
      .mentionTapHandling(
        contacts: { chatViewModel.allContacts },
        radioID: session.radioID,
        shouldSuppressOpen: { selectedRoomMessage != nil }
      )
      .chatBottomChrome(canvas: theme.surfaces?.canvas ?? Color(.systemBackground)) {
        if searchState.isActive {
          ChatSearchFindBar(searchState: searchState)
        } else if !session.isConnected {
          makeDisconnectedBanner()
        } else if session.canPost {
          makeInputBar()
        } else {
          makeReadOnlyBanner()
        }
      }
      .animation(.default, value: session.isConnected)
      .navigationHeader(
        title: session.name,
        subtitle: connectionStatus,
        contentScrollsUnderBar: true,
        titleIcon: AnyView(NodeAvatar(publicKey: session.publicKey, role: .roomServer, size: 30)),
        onTitleTap: { showingRoomInfo = true }
      )
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button(L10n.Chats.Chats.Search.action, systemImage: "magnifyingglass") {
            searchState.activate()
          }
          .keyboardShortcut("f", modifiers: .command)
        }
        ToolbarItem(placement: .primaryAction) {
          if viewModel.isRefreshing {
            ProgressView(L10n.RemoteNodes.RemoteNodes.Status.refresh)
              .labelsHidden()
          } else {
            Button(L10n.RemoteNodes.RemoteNodes.Status.refresh, systemImage: "arrow.clockwise") {
              let room = session
              Task { await viewModel.refreshMessages(for: room) }
            }
            .disabled(!session.isConnected || appState.connectionSnapshot(for: session.radioID) == nil)
          }
        }
        if #unavailable(iOS 26) {
          ToolbarItem(placement: .primaryAction) {
            Button(L10n.RemoteNodes.RemoteNodes.Room.infoTitle, systemImage: "info.circle") {
              showingRoomInfo = true
            }
          }
        }
      }
      .sheet(isPresented: $searchState.isShowingResultsSheet) {
        ChatSearchResultsSheet(searchState: searchState)
      }
      .sheet(isPresented: $showingRoomInfo) {
        RoomInfoSheet(session: session)
          .environment(\.chatViewModel, chatViewModel)
      }
      .sheet(item: $roomToAuthenticate) { sessionToAuth in
        RoomAuthenticationSheet(session: sessionToAuth) { authenticatedSession in
          roomToAuthenticate = nil
          session = authenticatedSession
          Task { await viewModel.loadMessages(for: authenticatedSession) }
        }
        .presentationSizing(.page)
      }
      .sheet(item: $selectedRoomMessage) { message in
        RoomMessageActionsSheet(
          message: message,
          availability: RoomMessageActionAvailability(
            message: message,
            session: session
          ),
          onAction: { dispatch($0, for: message) }
        )
      }
      .sheet(item: $sendDMContext) { context in
        SendDMSheet(
          senderName: context.senderName,
          radioID: context.radioID,
          unverifiedNickname: context.unverifiedNickname
        ) { contact in
          appState.navigation.navigateToChat(with: contact)
        }
      }
      .task {
        let radioID = session.radioID
        viewModel.configure(
          roomServerService: { appState.connectionSnapshot(for: radioID)?.services.roomServerService },
          dataStore: { appState.currentRadioID == radioID ? appState.offlineDataStore : nil },
          syncCoordinator: { appState.connectionSnapshot(for: radioID)?.services.syncCoordinator },
          notificationService: { appState.connectionSnapshot(for: radioID)?.services.notificationService }
        )
        searchState.configure(
          dataStore: { appState.currentRadioID == radioID ? appState.offlineDataStore : nil },
          scope: .room(
            radioID: session.radioID,
            sessionID: session.id,
            title: session.name,
            isDisconnected: !session.isConnected
          ),
          onLoadHit: { hit in
            await viewModel.ensureMessagesLoaded(for: session)
            if viewModel.lastLoadFailed {
              return .failed
            }
            return viewModel.tiledRows.contains(where: { $0.id == hit.id }) ? .loaded : .messageNotFound
          },
          onScrollToHit: { id in
            scrollToTargetID = id
            scrollToTargetRequest += 1
          }
        )
        chatViewModel.configure(
          dependencies: appState.makeChatViewModelDependencies(radioID: radioID),
          onNavigateToMap: { appState.navigation.navigateToMap(coordinate: $0) },
          linkPreviewCache: nil,
          chatCoordinatorRegistry: nil,
          conversation: nil
        )
        await chatViewModel.loadAllContacts(radioID: session.radioID)
        viewModel.applyPreferredLanguageCode(resolvedPreferredLanguage(from: locale))
        viewModel.applyTranslationOffersEnabled(translationOffersEnabled)
        viewModel.applyFormattingStyle(currentFormattingStyle)
        await viewModel.loadMessages(for: session)
        deliverPendingRoomScrollIfNeeded()
      }
      .task(id: viewModel.hasLoadedOnce ? appState.navigation.pendingScrollTarget?.requestID : nil) {
        deliverPendingRoomScrollIfNeeded()
      }
      .conversationTranslationSession(
        configuration: $translationConfiguration,
        request: $viewModel.translationSessionRequest,
        perform: { translator, request in
          let result = await viewModel.performPendingTranslation(using: translator, for: request)
          if case let .presentSystemOverlay(text: text) = result {
            systemTranslationText = text
            showSystemTranslation = true
          }
          return result
        }
      )
      // Overlay after `.conversationTranslationSession`: `.translationPresentation`
      // must not sit in that modifier's `.translationTask` content tree.
      .background {
        Color.clear
          .accessibilityHidden(true)
          .translationPresentation(
            isPresented: $showSystemTranslation,
            text: systemTranslationText
          )
      }
      .onChange(of: locale) { _, newLocale in
        viewModel.applyPreferredLanguageCode(resolvedPreferredLanguage(from: newLocale))
      }
      .onChange(of: translationTargetLanguage) { _, _ in
        viewModel.applyPreferredLanguageCode(resolvedPreferredLanguage(from: locale))
      }
      .onChange(of: translationOffersEnabled) { _, enabled in
        viewModel.applyTranslationOffersEnabled(enabled)
      }
      .task(id: currentFormattingStyle) {
        viewModel.applyFormattingStyle(currentFormattingStyle)
      }
      .errorAlert($viewModel.errorMessage)
      .onChange(of: appState.contactsVersion) { _, _ in
        // Keep the mention-resolution snapshot fresh: a contact added after the
        // room opened must be tappable without reopening the screen.
        Task { await chatViewModel.loadAllContacts(radioID: session.radioID) }
      }
      .task(id: scenePhase == .active ? appState.servicesVersion : nil) {
        guard scenePhase == .active else { return }
        // Reassert the active room when servicesVersion changes because reconnect replaces NotificationService.
        appState.connectionSnapshot(for: session.radioID)?.services.notificationService.setActiveConversation(roomSessionID: session.id)
        await startSessionKeepAlive()
      }
      .task(id: scenePhase != .background) {
        guard scenePhase != .background else { return }
        for await event in appState.messageEventStream.events() {
          await viewModel.handleEvent(event)
        }
      }
      .onChange(of: appState.sessionStateChangeCount) { _, _ in
        Task {
          await viewModel.refreshSession()
          if let updated = viewModel.session {
            session = updated
          }
        }
      }
      .task(id: scenePhase == .active && session.isConnected) {
        guard scenePhase == .active, session.isConnected else { return }
        await startSessionKeepAlive()
      }
      .onChange(of: session.isConnected) { _, isConnected in
        if isConnected {
          AccessibilityNotification.Announcement(
            L10n.RemoteNodes.RemoteNodes.Room.reconnected
          ).post()
        }
      }
      .onChange(of: scenePhase) { oldPhase, newPhase in
        if newPhase == .active {
          if oldPhase == .background, viewModel.hasLoadedOnce {
            Task { await viewModel.loadMessages(for: session) }
          }
          // Re-clear the tray: notifications usually arrive while
          // backgrounded with this room already on screen.
          Task {
            guard let source = appState.connectionSnapshot(for: session.radioID) else { return }
            let context = ConnectionCallbackContext(source)
            await source.services.notificationService.removeDeliveredNotifications(forRoomSessionID: session.id)
            guard !Task.isCancelled, context.isCurrent(appState.connectionManager),
                  source.services.isAcceptingRuntimeWork else { return }
            await source.services.notificationService.updateBadgeCount {
              context.isCurrent(appState.connectionManager) && source.services.isAcceptingRuntimeWork
            }
          }
          Task { await startSessionKeepAlive() }
        }
      }
      .onChange(of: session) { _, updated in
        searchState.updateScope(.room(
          radioID: updated.radioID,
          sessionID: updated.id,
          title: updated.name,
          isDisconnected: !updated.isConnected
        ))
      }
      .onDisappear {
        searchState.cancelTasks()
        viewModel.cancelPendingTranslation()
        appState.meshSeqPlaybackController.stop(ifScopeMatches: .room(session.id))
        // Only clear if this room still owns the active slot; a newer room's
        // .task may have already claimed it before this view tears down.
        let source = appState.connectionSnapshot(for: session.radioID)
        if source?.services.notificationService.activeRoomSessionID == session.id {
          source?.services.notificationService.activeRoomSessionID = nil
        }
        Task {
          await source?.services.remoteNodeService.stopSessionKeepAlive(
            sessionID: session.id
          )
        }
      }
  }

  private var currentFormattingStyle: RoomConversationViewModel.FormattingStyle {
    RoomConversationViewModel.FormattingStyle(
      theme: theme,
      colorScheme: colorScheme,
      contrast: colorSchemeContrast
    )
  }

  private func startSessionKeepAlive() async {
    guard scenePhase == .active,
          session.isConnected,
          let source = appState.connectionSnapshot(for: session.radioID) else { return }
    await source.services.remoteNodeService.startSessionKeepAlive(sessionID: session.id, publicKey: session.publicKey)
  }

  private var connectionStatus: String {
    if session.isConnected {
      return session.permissionLevel.localizedName
    }
    return L10n.RemoteNodes.RemoteNodes.Room.disconnected
  }

  private func resolvedPreferredLanguage(from locale: Locale) -> String {
    TranslationTargetPreference(rawValue: translationTargetLanguage)
      .resolvedLanguageCode(appLocale: locale)
  }

  // MARK: - Subviews

  private var hasMatchingPendingScrollTarget: Bool {
    appState.navigation.pendingScrollTarget?.matches(kind: .room, conversationID: session.id) ?? false
  }

  private func deliverPendingRoomScrollIfNeeded() {
    guard viewModel.hasLoadedOnce,
          let target = appState.navigation.takePendingScrollTargetRequest(
            matchingKind: .room,
            conversationID: session.id
          ) else {
      return
    }
    guard viewModel.tiledRows.contains(where: { $0.id == target.messageID }) else { return }
    scrollToTargetID = target.messageID
    scrollToTargetRequest += 1
    if !target.highlightTokens.isEmpty {
      searchState.applyTransientHighlight(messageID: target.messageID, tokens: target.highlightTokens)
    }
  }

  private func makeMessagesView() -> some View {
    MessagesView(
      viewModel: viewModel,
      hasLoadedOnce: viewModel.hasLoadedOnce,
      isWithholdingForPendingScroll: !hasPresentedInitialRoomSnapshot && hasMatchingPendingScrollTarget,
      tiledRows: viewModel.tiledRows,
      isAtBottom: $isAtBottom,
      unreadCount: $unreadCount,
      scrollToBottomRequest: scrollToBottomRequest,
      scrollToTargetRequest: scrollToTargetRequest,
      scrollToTargetID: scrollToTargetID,
      suppressAutoScrollOnAppend: searchState.isActive,
      searchHighlight: searchState.highlight,
      session: session,
      theme: theme,
      playbackController: appState.meshSeqPlaybackController,
      onInitialTargetConsumed: { hasPresentedInitialRoomSnapshot = true },
      onRetry: { id in
        Task { await viewModel.retryMessage(id: id) }
      },
      onLongPress: { message in
        ChatKeyboardLift.resignFirstResponder()
        selectedRoomMessage = message
      },
      onTranslationAction: { handleInBubbleTranslation(for: $0) }
    )
  }

  private func makeInputBar() -> some View {
    let cachedRoomSeqCanSend = roomDraftCache.canSend(for: viewModel.composingText)
    return ChatInputBar(
      text: $viewModel.composingText,
      focusRequest: inputFocusRequest,
      placeholder: L10n.RemoteNodes.RemoteNodes.Room.publicMessage,
      maxBytes: ProtocolLimits.maxDirectMessageLength,
      externalBudgetCanSend: cachedRoomSeqCanSend.map { cached in
        { candidate in
          candidate == viewModel.composingText ? cached : (roomDraftCache.canSend(for: candidate) ?? (candidate.utf8.count <= ProtocolLimits.maxDirectMessageLength))
        }
      },
      isEncrypted: false
    ) { text in
      searchState.clearTransientHighlight()
      scrollToBottomRequest += 1
      Task { await viewModel.sendMessage(text: text) }
    }
  }

  private func makeReadOnlyBanner() -> some View {
    RoomStatusBanner(
      icon: "eye",
      title: L10n.RemoteNodes.RemoteNodes.Room.viewOnlyBanner,
      hint: L10n.RemoteNodes.RemoteNodes.Room.viewOnlyHint,
      style: AnyShapeStyle(.secondary),
      isBold: false,
      action: { roomToAuthenticate = session }
    )
  }

  private func makeDisconnectedBanner() -> some View {
    RoomStatusBanner(
      icon: "exclamationmark.triangle.fill",
      title: L10n.RemoteNodes.RemoteNodes.Room.disconnectedBanner,
      hint: L10n.RemoteNodes.RemoteNodes.Room.disconnectedHint,
      style: AnyShapeStyle(.orange),
      isBold: true,
      action: {
        guard appState.connectionSnapshot(for: session.radioID) != nil else { return }
        roomToAuthenticate = session
      }
    )
  }
}

// MARK: - Message Actions

extension RoomConversationView {
  private func dispatch(_ action: RoomMessageAction, for message: RoomMessageDTO) {
    switch action {
    case .copy:
      UIPasteboard.general.string = viewModel.displayedText(for: message)
    case .translate:
      let stripped = MeshSeqCodec.proseExcludingSequences(from: message.text)
      if !stripped.isEmpty {
        presentSystemTranslation(text: MECPCatalog.displayText(stripped))
      }
    case .reply:
      handleReply(for: message)
    case .sendDM:
      handleSendDM(for: message)
    case .sendAgain:
      Task { await viewModel.sendMessage(text: message.text) }
    }
  }

  private func presentSystemTranslation(text: String) {
    systemTranslationText = text
    Task {
      try? await Task.sleep(for: MessageActionsPresentation.dismissalDelay)
      showSystemTranslation = true
    }
  }

  private func handleInBubbleTranslation(for messageID: UUID) {
    if case .showing? = viewModel.translationPhases[messageID] {
      viewModel.performTranslationAction(for: messageID)
      return
    }
    if TranslationTargetPreference.usesSystemOverlay(
      languageRawValue: translationTargetLanguage,
      useDefaultTranslationApp: useDefaultTranslationApp
    ) {
      guard let rawText = viewModel.messages.first(where: { $0.id == messageID })?.text else { return }
      let stripped = MeshSeqCodec.proseExcludingSequences(from: rawText)
      guard !stripped.isEmpty else { return }
      systemTranslationText = MECPCatalog.displayText(stripped)
      showSystemTranslation = true
      return
    }
    viewModel.performTranslationAction(for: messageID)
  }

  private func handleReply(for message: RoomMessageDTO) {
    if replyWithQuote {
      viewModel.composingText = MentionUtilities.buildReplyText(
        mentionName: message.authorDisplayName, messageText: message.text
      )
    } else {
      viewModel.composingText = MentionUtilities.appendMention(
        for: message.authorDisplayName,
        to: viewModel.composingText
      )
    }
    // Raise the keyboard only after the actions sheet has finished dismissing;
    // a focus request issued while it is still animating away is lost.
    Task {
      try? await Task.sleep(for: MessageActionsPresentation.dismissalDelay)
      inputFocusRequest += 1
    }
  }

  private func handleSendDM(for message: RoomMessageDTO) {
    Task {
      try? await Task.sleep(for: MessageActionsPresentation.dismissalDelay)
      sendDMContext = SendDMContext(
        senderName: message.authorDisplayName,
        radioID: session.radioID,
        unverifiedNickname: nil
      )
    }
  }
}

// MARK: - Messages View

private struct MessagesView: View {
  var viewModel: RoomConversationViewModel
  let hasLoadedOnce: Bool
  let isWithholdingForPendingScroll: Bool
  let tiledRows: [RoomTiledRow]
  @Binding var isAtBottom: Bool
  @Binding var unreadCount: Int
  let scrollToBottomRequest: Int
  let scrollToTargetRequest: Int
  let scrollToTargetID: UUID?
  let suppressAutoScrollOnAppend: Bool
  let searchHighlight: ChatSearchHighlightState
  let session: RemoteNodeSessionDTO
  let theme: Theme
  let playbackController: MeshSeqPlaybackController
  let onInitialTargetConsumed: () -> Void
  let onRetry: (UUID) -> Void
  let onLongPress: (RoomMessageDTO) -> Void
  let onTranslationAction: (UUID) -> Void

  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var incomingAvatarFlight = IncomingAvatarFlight()

  var body: some View {
    Group {
      if !hasLoadedOnce || isWithholdingForPendingScroll {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if tiledRows.isEmpty {
        EmptyMessagesView(session: session)
      } else {
        ChatTiledView(
          items: tiledRows,
          cellContent: { row in
            messageBubble(for: row)
              .environment(\.appTheme, theme)
              .environment(\.openURL, openURL)
              .environment(\.meshSeqPlayback, playbackController)
              .environment(\.incomingAvatarFlight, incomingAvatarFlight)
              .environment(\.chatSearchHighlight, searchHighlight)
          },
          contentBackground: theme.surfaces?.canvas,
          isAtBottom: $isAtBottom,
          unreadCount: $unreadCount,
          scrollToBottomRequest: scrollToBottomRequest,
          countsTowardUnread: { !$0.message.isFromSelf },
          scrollToTargetRequest: scrollToTargetRequest,
          scrollTargetID: scrollToTargetID,
          suppressAutoScrollOnAppend: suppressAutoScrollOnAppend,
          initialScrollTargetID: scrollToTargetID,
          onInitialTargetConsumed: onInitialTargetConsumed
        )
        .overlay {
          incomingAvatarFlight.overlay()
        }
        .onAppear {
          viewModel.incomingAvatarFlight = incomingAvatarFlight
          incomingAvatarFlight.isAtBottom = isAtBottom
          incomingAvatarFlight.reduceMotion = reduceMotion
        }
        .onChange(of: isAtBottom, initial: true) { _, atBottom in
          incomingAvatarFlight.isAtBottom = atBottom
        }
        .onChange(of: reduceMotion, initial: true) { _, reduce in
          incomingAvatarFlight.reduceMotion = reduce
        }
      }
    }
    .themedCanvas(theme)
  }

  private func messageBubble(for row: RoomTiledRow) -> some View {
    RoomMessageBubble(
      message: row.message,
      showTimestamp: row.showTimestamp,
      showSenderName: row.showSenderName,
      showAvatar: row.showAvatar,
      translation: row.translation,
      meshSeqs: row.meshSeqs,
      proseText: row.proseText,
      formattedProse: row.formattedProse,
      playbackScope: .room(session.id),
      onRetry: row.message.status == .failed ? {
        onRetry(row.message.id)
      } : nil,
      onLongPress: onLongPress,
      onTranslationAction: { onTranslationAction(row.message.id) },
      onToggleMeshSeqPlayback: { index, canonicalText, defaultLoop in
        let target = MeshSeqPlaybackTarget.message(id: row.message.id, index: index, scope: .room(session.id))
        playbackController.togglePlay(
          target: target,
          canonicalText: canonicalText,
          defaultLoop: defaultLoop
        )
      },
      onToggleMeshSeqLoop: { index, canonicalText, defaultLoop in
        let target = MeshSeqPlaybackTarget.message(id: row.message.id, index: index, scope: .room(session.id))
        playbackController.toggleLoop(
          target: target,
          canonicalText: canonicalText,
          defaultLoop: defaultLoop
        )
      }
    )
  }
}

// MARK: - Empty Messages View

private struct EmptyMessagesView: View {
  let session: RemoteNodeSessionDTO

  var body: some View {
    VStack(spacing: 16) {
      NodeAvatar(publicKey: session.publicKey, role: .roomServer, size: 80)

      Text(session.name)
        .font(.title2)
        .bold()

      Text(L10n.RemoteNodes.RemoteNodes.Room.noMessagesYet)
        .foregroundStyle(.secondary)

      if session.canPost {
        Text(L10n.RemoteNodes.RemoteNodes.Room.beFirstToPost)
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding()
  }
}

// MARK: - Room Status Banner

private struct RoomStatusBanner: View {
  let icon: String
  let title: String
  let hint: String
  let style: AnyShapeStyle
  let isBold: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: 2) {
        HStack {
          Image(systemName: icon)
          Text(title)
        }
        .bold(isBold)
        Text(hint)
          .font(.caption)
      }
      .font(.subheadline)
      .foregroundStyle(style)
      .frame(maxWidth: .infinity)
      .padding()
      .background(.bar)
    }
    .accessibilityLabel(title)
    .accessibilityHint(hint)
  }
}

extension RoomConversationView {
  @MainActor
  private final class UnicastMeshSeqBudgetCache {
    private var lastText: String?
    private var lastCanSend: Bool?

    func canSend(for text: String) -> Bool? {
      if lastText == text { return lastCanSend }
      let evaluated = MeshSeqCodec.unicastDraftCanSend(
        text,
        maxBytes: ProtocolLimits.maxDirectMessageLength
      )
      lastText = text
      lastCanSend = evaluated
      return evaluated
    }
  }
}

#Preview {
  NavigationStack {
    RoomConversationView(
      session: RemoteNodeSessionDTO(
        radioID: UUID(),
        publicKey: Data(repeating: 0x42, count: 32),
        name: "Test Room",
        role: .roomServer,
        isConnected: true,
        permissionLevel: .readWrite
      )
    )
  }
  .environment(\.appState, AppState())
}
