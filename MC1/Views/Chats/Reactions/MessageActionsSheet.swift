import MC1Services
import SwiftUI

struct MessageActionsSheet: View {
  @Environment(\.appState) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  let message: MessageDTO
  let senderResolution: NodeNameResolution
  let wireSenderName: String?
  let activeRegionName: String?
  let recentEmojis: [String]
  let onAction: (MessageAction) -> Void

  init(
    message: MessageDTO,
    senderResolution: NodeNameResolution,
    wireSenderName: String? = nil,
    activeRegionName: String? = nil,
    recentEmojis: [String],
    onAction: @escaping (MessageAction) -> Void
  ) {
    self.message = message
    self.senderResolution = senderResolution
    self.wireSenderName = wireSenderName
    self.activeRegionName = activeRegionName
    self.recentEmojis = recentEmojis
    self.onAction = onAction
  }

  private var availability: MessageActionAvailability {
    MessageActionAvailability(message: message)
  }

  private func performAction(_ action: MessageAction) {
    if action == .delete || action == .blockSender {
      destructiveHapticTrigger += 1
    }
    onAction(action)
    dismiss()
  }

  @State private var destructiveHapticTrigger = 0
  @State private var showEmojiPicker = false
  @State private var showQuickRepliesSettings = false
  @State private var isDetailExpanded = false
  @State private var repeats: [MessageRepeatDTO]?
  @State private var selectedArrivalID: UUID?
  @State private var errorMessage: String?
  @State private var pathViewModel = MessagePathViewModel()

  private var arrivals: [MessagePathArrival] {
    MessagePathArrivals.assemble(message: message, repeats: repeats ?? [])
  }

  private var activeArrival: MessagePathArrival? {
    MessagePathArrivals.selectedArrival(preferred: selectedArrivalID, in: arrivals)
  }

  private var selectedNonFirstArrivalIndex: Int? {
    guard arrivals.count > 1,
          let activeArrival,
          let index = arrivals.firstIndex(where: { $0.id == activeArrival.id }),
          index > 0 else {
      return nil
    }
    return index
  }

  private var showsQuickReplyContainer: Bool {
    !message.isOutgoing && !appState.quickRepliesStore.messageReplyTemplates.isEmpty
  }

  private var shouldRequestLocation: Bool {
    !message.isOutgoing
      && appState.quickRepliesStore.messageReplyTokens.contains(where: \.requiresLocation)
      && appState.locationService.isAuthorized
      && appState.locationService.currentLocation == nil
  }

  var body: some View {
    VStack(spacing: 0) {
      ActionsPreviewHeader(
        message: message,
        senderResolution: senderResolution
      )

      Divider()

      if availability.canReact, !dynamicTypeSize.isAccessibilitySize {
        ActionsEmojiSection(
          recentEmojis: recentEmojis,
          showEmojiPicker: $showEmojiPicker,
          onSelectEmoji: { performAction(.react($0)) }
        )
        Divider()
      }

      if !dynamicTypeSize.isAccessibilitySize, showsQuickReplyContainer {
        quickReplySection
      }

      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            if availability.canReact, dynamicTypeSize.isAccessibilitySize {
              ActionsEmojiSection(
                recentEmojis: recentEmojis,
                showEmojiPicker: $showEmojiPicker,
                onSelectEmoji: { performAction(.react($0)) }
              )
              Divider()
            }
            if dynamicTypeSize.isAccessibilitySize, showsQuickReplyContainer {
              quickReplySection
            }
            ActionsButtonsSection(
              availability: availability,
              onSelectAction: performAction
            )
            ActionsDetailsSection(
              message: message,
              availability: availability,
              isDetailExpanded: $isDetailExpanded,
              repeats: repeats,
              pathViewModel: pathViewModel,
              arrivals: arrivals,
              selectedArrivalID: $selectedArrivalID
            )
            ActionsDestructiveSection(
              availability: availability,
              onSelectAction: performAction
            )
          }
        }
        .onChange(of: isDetailExpanded) { _, expanded in
          if expanded {
            withAnimation(reduceMotion ? nil : .default) {
              proxy.scrollTo("expandedContent", anchor: .top)
            }
          }
        }
      }
    }
    .presentationDetents(
      (horizontalSizeClass == .regular || dynamicTypeSize.isAccessibilitySize)
        ? [.large] : [.medium, .large]
    )
    .presentationContentInteraction(.scrolls)
    .presentationDragIndicator(.visible)
    .presentationBackground(Color(.systemBackground))
    .sensoryFeedback(.warning, trigger: destructiveHapticTrigger)
    .errorAlert($errorMessage, retryAction: { Task { await loadPathExtras() } })
    .sheet(isPresented: $showQuickRepliesSettings) {
      QuickRepliesSettingsSheet()
    }
    .task { await loadPathExtras() }
    .task(id: shouldRequestLocation) {
      if shouldRequestLocation {
        appState.locationService.requestLocation()
      }
    }
  }

  private var quickReplySection: some View {
    MessageActionsQuickReplyStrip(
      message: message,
      wireSenderName: wireSenderName,
      activeRegionName: activeRegionName,
      activeArrival: activeArrival,
      selectedArrivalIndex: selectedNonFirstArrivalIndex,
      arrivalCount: repeats != nil ? arrivals.count : MessagePathArrivals.arrivalCount(for: message),
      pathViewModel: pathViewModel,
      onSelect: { performAction(.quickReply($0)) },
      onCustomize: { showQuickRepliesSettings = true }
    )
  }

  /// Process-lifetime store so extras survive disconnect; ServiceContainer
  /// is torn down on disconnect and must not be the read path.
  private func loadPathExtras() async {
    guard availability.showsPathDetail else { return }
    do {
      async let loadedContacts: Void = pathViewModel.loadContacts(
        dataStore: appState.offlineDataStore,
        radioID: message.radioID
      )
      guard let store = appState.offlineDataStore else {
        repeats = []
        errorMessage = L10n.Chats.Chats.Path.extrasLoadFailed
        await loadedContacts
        return
      }
      let fetched = try await store.fetchMessageRepeats(messageID: message.id)
      repeats = fetched
      await loadedContacts
    } catch is CancellationError {
      return
    } catch {
      repeats = []
      errorMessage = L10n.Chats.Chats.Path.extrasLoadFailed
    }
  }
}

private struct MessageActionsQuickReplyStrip: View {
  let message: MessageDTO
  let wireSenderName: String?
  let activeRegionName: String?
  let activeArrival: MessagePathArrival?
  let selectedArrivalIndex: Int?
  let arrivalCount: Int
  let pathViewModel: MessagePathViewModel
  let onSelect: (String) -> Void
  let onCustomize: () -> Void

  @Environment(\.appState) private var appState
  @Environment(\.scenePhase) private var scenePhase

  private var needsClock: Bool {
    appState.quickRepliesStore.messageReplyTokens.contains(where: \.usesCurrentTime)
  }

  private var needsHopNames: Bool {
    let tokens = appState.quickRepliesStore.messageReplyTokens
    return tokens.contains(.firstHopName) || tokens.contains(.lastHopName)
  }

  private func exactRepeaterName(for hopData: Data?) -> String? {
    guard !pathViewModel.isLoading, let hopData else { return nil }
    let resolution = pathViewModel.repeaterResolution(
      for: hopData,
      userLocation: appState.bestAvailableLocation
    )
    guard resolution.matchKind == .exact else { return nil }
    return resolution.displayName
  }

  var body: some View {
    TimelineView(ForegroundMinuteSchedule(isPaused: !needsClock || scenePhase == .background)) { timeline in
      let requiredTokens = appState.quickRepliesStore.messageReplyTokens
      let hops = needsHopNames ? (activeArrival?.pathHops ?? []) : []
      let firstHopName = exactRepeaterName(for: hops.first?.data)
      let lastHopName = exactRepeaterName(for: hops.last?.data)
      let context = QuickReplyContext.makeReply(
        message: message,
        activeArrival: activeArrival,
        arrivalCount: arrivalCount,
        wireSenderName: wireSenderName,
        activeRegionName: activeRegionName,
        firstHopName: firstHopName,
        lastHopName: lastHopName,
        appState: appState,
        requiredTokens: requiredTokens,
        now: timeline.date
      )
      let format = appState.quickRepliesStore.pathFormat
      let items: [ActionsQuickReplySection.Item] = appState.quickRepliesStore.messageReplyTemplates.compactMap { template in
        guard let text = QuickReplyResolver.resolve(template, context: context, format: format) else {
          return nil
        }
        return ActionsQuickReplySection.Item(id: template.id, text: text)
      }

      if !items.isEmpty {
        ActionsQuickReplySection(
          items: items,
          selectedArrivalIndex: selectedArrivalIndex,
          onSelect: onSelect,
          onCustomize: onCustomize
        )
        Divider()
      }
    }
  }
}

#Preview("Outgoing Message") {
  let message = Message(
    radioID: UUID(),
    contactID: UUID(),
    text: "Hello world!",
    directionRawValue: MessageDirection.outgoing.rawValue,
    statusRawValue: MessageStatus.delivered.rawValue
  )
  message.roundTripTime = 234
  message.heardRepeats = 2
  return MessageActionsSheet(
    message: MessageDTO(from: message),
    senderResolution: NodeNameResolution(displayName: "My Device", matchKind: .exact),
    recentEmojis: RecentEmojisStore.defaultEmojis,
    onAction: { _ in }
  )
}

#Preview("Incoming Message") {
  let message = Message(
    radioID: UUID(),
    contactID: UUID(),
    text: "Hey, can you meet me at the coffee shop downtown later today? I have something important to discuss.",
    directionRawValue: MessageDirection.incoming.rawValue,
    statusRawValue: MessageStatus.delivered.rawValue,
    pathLength: 2
  )
  message.pathNodes = Data([0xA3, 0x7F])
  message.snr = 8.5
  return MessageActionsSheet(
    message: MessageDTO(from: message),
    senderResolution: NodeNameResolution(displayName: "Alice", matchKind: .exact),
    recentEmojis: RecentEmojisStore.defaultEmojis,
    onAction: { _ in }
  )
}
