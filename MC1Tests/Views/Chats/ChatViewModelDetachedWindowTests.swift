import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("ChatViewModel detached window & search jump", .serialized)
@MainActor
struct ChatViewModelDetachedWindowTests {
  private func makeStore() throws -> PersistenceStore {
    let container = try PersistenceStore.createContainer(inMemory: true)
    return PersistenceStore(modelContainer: container)
  }

  private func makeContact(radioID: UUID) -> ContactDTO {
    ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
      name: "Alice",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 1,
      outPath: Data([0x01]),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  private func makeChannel(radioID: UUID, index: UInt8 = 1) -> ChannelDTO {
    ChannelDTO(
      id: UUID(),
      radioID: radioID,
      index: index,
      name: "General",
      secret: Data(),
      isEnabled: true,
      lastMessageDate: nil,
      unreadCount: 0,
      unreadMentionCount: 0,
      notificationLevel: .all,
      isPinned: false
    )
  }

  private func makeDirectMessage(
    id: UUID = UUID(),
    radioID: UUID,
    contactID: UUID,
    timestamp: UInt32,
    text: String,
    direction: MessageDirection = .incoming
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: text,
      timestamp: timestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: direction,
      status: direction == .outgoing ? .sent : .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: false,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  private func makeChannelMessage(
    id: UUID = UUID(),
    radioID: UUID,
    channelIndex: UInt8,
    senderNodeName: String?,
    timestamp: UInt32,
    text: String,
    direction: MessageDirection = .incoming
  ) -> MessageDTO {
    MessageDTO(
      id: id,
      radioID: radioID,
      contactID: nil,
      channelIndex: channelIndex,
      text: text,
      timestamp: timestamp,
      createdAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
      direction: direction,
      status: direction == .outgoing ? .sent : .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: senderNodeName,
      isRead: false,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  @Test(arguments: [false, true])
  func `centered cold-open loads bounded detached window and missing target falls back to live tail`(
    isChannel: Bool
  ) async throws {
    let store = try makeStore()
    let radioID = UUID()
    let contact = makeContact(radioID: radioID)
    let channel = makeChannel(radioID: radioID)
    if isChannel {
      try await store.saveChannel(channel)
    } else {
      try await store.saveContact(contact)
    }

    var ids: [UUID] = []
    for index in 1...180 {
      let id = UUID()
      ids.append(id)
      let sender = index == 45 ? "HistoricalSender" : "RegularSender"
      let message = isChannel
        ? makeChannelMessage(
          id: id,
          radioID: radioID,
          channelIndex: channel.index,
          senderNodeName: sender,
          timestamp: UInt32(index * 10),
          text: "Message \(index)"
        )
        : makeDirectMessage(
          id: id,
          radioID: radioID,
          contactID: contact.id,
          timestamp: UInt32(index * 10),
          text: "Message \(index)"
        )
      try await store.saveMessage(message)
    }

    let conversation: ChatConversationType = isChannel ? .channel(channel) : .dm(contact)
    let registry = ChatCoordinatorRegistry(dataStore: store)
    let deepID = ids[44]

    let centeredViewModel = ChatViewModel()
    centeredViewModel.configure(
      dependencies: .testDefaults(dataStore: { store }, currentRadioID: { radioID }),
      onNavigateToMap: nil,
      linkPreviewCache: nil,
      chatCoordinatorRegistry: registry,
      conversation: conversation
    )

    let centeredLoaded = if isChannel {
      await centeredViewModel.primeInitialChannelMessages(
        for: channel,
        populateMode: .centered(messageID: deepID)
      )
    } else {
      await centeredViewModel.primeInitialMessages(
        for: contact,
        populateMode: .centered(messageID: deepID)
      )
    }
    await centeredViewModel.coordinator?.buildItemsTask?.value

    #expect(centeredLoaded)
    #expect(centeredViewModel.renderState.hasNewerMessages)
    #expect(centeredViewModel.messagesByID[deepID] != nil)
    #expect(centeredViewModel.messagesByID[ids[179]] == nil)
    #expect(centeredViewModel.messages.count <= (ChatCoordinator.centeredWindowHalfSize * 2) + 1)
    if isChannel {
      #expect(centeredViewModel.channelSenderNames.contains("HistoricalSender"))
    }

    // Missing centered ID must fall back to a live-tail .replace open.
    let fallbackRegistry = ChatCoordinatorRegistry(dataStore: store)
    let fallbackViewModel = ChatViewModel()
    fallbackViewModel.configure(
      dependencies: .testDefaults(dataStore: { store }, currentRadioID: { radioID }),
      onNavigateToMap: nil,
      linkPreviewCache: nil,
      chatCoordinatorRegistry: fallbackRegistry,
      conversation: conversation
    )

    let fallbackLoaded = if isChannel {
      await fallbackViewModel.primeInitialChannelMessages(
        for: channel,
        populateMode: .centered(messageID: UUID())
      )
    } else {
      await fallbackViewModel.primeInitialMessages(
        for: contact,
        populateMode: .centered(messageID: UUID())
      )
    }
    await fallbackViewModel.coordinator?.buildItemsTask?.value

    #expect(fallbackLoaded)
    #expect(!fallbackViewModel.renderState.hasNewerMessages)
    #expect(fallbackViewModel.messagesByID[ids[179]] != nil)
  }

  @Test
  func `channel jumpToMessageForSearch, loadOlderMessages detached reaction gate, loadNewerMessages, and returnToLiveTail error banner`() async throws {
    struct SimulatedFailure: Error {}

    let store = try makeStore()
    let radioID = UUID()
    let channel = makeChannel(radioID: radioID)
    try await store.saveChannel(channel)

    let reactionService = ReactionService()
    var ids: [UUID] = []
    for index in 1...260 {
      let id = UUID()
      ids.append(id)
      let sender = switch index {
      case 40: "OlderPageSender"
      case 105: "DeepCenterSender"
      case 205: "NewerPageSender"
      default: "CommonSender"
      }
      try await store.saveMessage(makeChannelMessage(
        id: id,
        radioID: radioID,
        channelIndex: channel.index,
        senderNodeName: sender,
        timestamp: UInt32(index * 10),
        text: "Channel msg \(index)"
      ))
    }

    // Queue a pending reaction targeting a message in the older page so we can observe
    // whether reaction indexing ran while detached vs after tail re-attachment.
    let olderTargetID = ids[39]
    let reactionText = reactionService.buildReactionText(
      emoji: "❤️",
      targetSender: "OlderPageSender",
      targetText: "Channel msg 40",
      targetTimestamp: 400
    )
    let parsedReaction = try #require(ReactionParser.parse(reactionText))
    await reactionService.queuePendingReaction(
      parsed: parsedReaction,
      channelIndex: channel.index,
      senderNodeName: "Bob",
      rawText: reactionText,
      radioID: radioID
    )

    let conversation = ChatConversationType.channel(channel)
    let registry = ChatCoordinatorRegistry(dataStore: store)
    let viewModel = ChatViewModel()
    viewModel.configure(
      dependencies: .testDefaults(
        dataStore: { store },
        currentRadioID: { radioID },
        reactionService: { reactionService }
      ),
      onNavigateToMap: nil,
      linkPreviewCache: nil,
      chatCoordinatorRegistry: registry,
      conversation: conversation
    )
    #expect(await viewModel.primeInitialChannelMessages(for: channel, populateMode: .replace))

    #expect(await viewModel.jumpToMessageForSearch(id: ids[104]) == .loaded)
    #expect(viewModel.renderState.hasNewerMessages)
    #expect(viewModel.channelSenderNames.contains("DeepCenterSender"))

    // loadOlderMessages while detached registers OlderPageSender but must skip reaction indexing.
    await viewModel.loadOlderMessages()
    #expect(viewModel.messagesByID[olderTargetID] != nil)
    #expect(viewModel.channelSenderNames.contains("OlderPageSender"))
    #expect(try await store.fetchReactions(for: olderTargetID).isEmpty)

    // loadNewerMessages error surfaces errorBannerMessage.
    viewModel.timeline.loadNewerTestError = SimulatedFailure()
    await viewModel.loadNewerMessages()
    #expect(viewModel.errorBannerMessage == L10n.Chats.Chats.Error.loadOlderMessagesFailed)
    viewModel.timeline.loadNewerTestError = nil
    viewModel.errorBannerMessage = nil

    // Intermediate loadNewerMessages registers NewerPageSender while staying detached.
    await viewModel.loadNewerMessages()
    #expect(viewModel.renderState.hasNewerMessages)
    #expect(viewModel.channelSenderNames.contains("NewerPageSender"))

    // returnToLiveTail failure surfaces errorBannerMessage and returns false.
    viewModel.timeline.testPopulateError = SimulatedFailure()
    #expect(await !viewModel.returnToLiveTail())
    #expect(viewModel.errorBannerMessage == L10n.Chats.Chats.Error.loadOlderMessagesFailed)
    #expect(viewModel.renderState.hasNewerMessages)
    viewModel.timeline.testPopulateError = nil
    viewModel.errorBannerMessage = nil

    // Reaching live tail via loadNewerMessages re-attaches and enables reaction indexing.
    while viewModel.renderState.hasNewerMessages {
      await viewModel.loadNewerMessages()
    }
    #expect(!viewModel.renderState.hasNewerMessages)
    #expect(viewModel.messagesByID[ids[259]] != nil)
  }

  @Test(arguments: [false, true])
  func `sending while detached re-attaches live tail and incoming detached arrival increments signal once`(
    isChannel: Bool
  ) async throws {
    let store = try makeStore()
    let radioID = UUID()
    let services = ServiceContainer(
      session: MeshCoreSession(transport: MockTransport()),
      dataStore: store,
      radioID: radioID
    )
    let contact = makeContact(radioID: radioID)
    let channel = makeChannel(radioID: radioID)
    if isChannel {
      try await store.saveChannel(channel)
    } else {
      try await store.saveContact(contact)
    }

    var ids: [UUID] = []
    for index in 1...160 {
      let id = UUID()
      ids.append(id)
      let message = isChannel
        ? makeChannelMessage(
          id: id,
          radioID: radioID,
          channelIndex: channel.index,
          senderNodeName: "Sender",
          timestamp: UInt32(index * 10),
          text: "Message \(index)"
        )
        : makeDirectMessage(
          id: id,
          radioID: radioID,
          contactID: contact.id,
          timestamp: UInt32(index * 10),
          text: "Message \(index)"
        )
      try await store.saveMessage(message)
    }

    let conversation: ChatConversationType = isChannel ? .channel(channel) : .dm(contact)
    let registry = ChatCoordinatorRegistry(dataStore: store)
    let viewModel = ChatViewModel()
    viewModel.configure(
      dependencies: .testDefaults(
        dataStore: { store },
        messageService: { services.messageService },
        currentRadioID: { radioID },
        chatSendQueueService: { services.chatSendQueueService }
      ),
      onNavigateToMap: nil,
      linkPreviewCache: nil,
      chatCoordinatorRegistry: registry,
      conversation: conversation
    )
    if isChannel {
      #expect(await viewModel.primeInitialChannelMessages(for: channel, populateMode: .replace))
    } else {
      #expect(await viewModel.primeInitialMessages(for: contact, populateMode: .replace))
    }

    #expect(await viewModel.jumpToMessageForSearch(id: ids[30]) == .loaded)
    #expect(viewModel.renderState.hasNewerMessages)

    // Detached incoming arrival increments detachedUnreadArrivalSignal; outgoing does not.
    let detachedIncoming = isChannel
      ? makeChannelMessage(
        radioID: radioID,
        channelIndex: channel.index,
        senderNodeName: "Bob",
        timestamp: 1700,
        text: "Incoming while detached"
      )
      : makeDirectMessage(
        radioID: radioID,
        contactID: contact.id,
        timestamp: 1700,
        text: "Incoming while detached"
      )
    viewModel.appendMessageIfNew(detachedIncoming)
    #expect(viewModel.detachedUnreadArrivalSignal == 1)

    let detachedOutgoing = isChannel
      ? makeChannelMessage(
        radioID: radioID,
        channelIndex: channel.index,
        senderNodeName: nil,
        timestamp: 1705,
        text: "Outgoing while detached",
        direction: .outgoing
      )
      : makeDirectMessage(
        radioID: radioID,
        contactID: contact.id,
        timestamp: 1705,
        text: "Outgoing while detached",
        direction: .outgoing
      )
    viewModel.appendMessageIfNew(detachedOutgoing)
    #expect(viewModel.detachedUnreadArrivalSignal == 1)

    let didSend = if isChannel {
      await viewModel.sendChannelMessage(text: "Back to live tail")
    } else {
      await viewModel.sendMessage(text: "Back to live tail")
    }
    await viewModel.coordinator?.buildItemsTask?.value

    #expect(didSend)
    #expect(!viewModel.renderState.hasNewerMessages)
    #expect(viewModel.liveTailScrollSignal == 1)
    #expect(viewModel.detachedUnreadArrivalSignal == 1)
    #expect(viewModel.messages.contains { $0.text == "Back to live tail" })
    #expect(viewModel.items.contains { item in
      viewModel.messages.first(where: { $0.id == item.id })?.text == "Back to live tail"
    })
    await services.chatSendQueueService.shutdown()
  }
}
