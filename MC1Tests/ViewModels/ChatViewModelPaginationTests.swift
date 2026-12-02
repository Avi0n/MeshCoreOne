import Foundation
@testable import MC1
@testable import MC1Services
import SwiftData
import Testing

// MARK: - Test Helpers

private func createTestContact(
  id: UUID = UUID(),
  radioID: UUID,
  name: String = "TestContact"
) -> ContactDTO {
  ContactDTO(
    id: id,
    radioID: radioID,
    publicKey: Data((0..<ProtocolLimits.publicKeySize).map { _ in UInt8.random(in: 0...255) }),
    name: name,
    typeRawValue: ContactType.chat.rawValue,
    flags: 0,
    outPathLength: 2,
    outPath: Data([0x01, 0x02]),
    lastAdvertTimestamp: UInt32(Date().timeIntervalSince1970),
    latitude: 0,
    longitude: 0,
    lastModified: UInt32(Date().timeIntervalSince1970),
    lastHeardTimestamp: nil,
    nickname: nil,
    isBlocked: false,
    isMuted: false,
    isFavorite: false,
    lastMessageDate: Date(),
    unreadCount: 0
  )
}

private func createTestChannel(
  id: UUID = UUID(),
  radioID: UUID,
  index: UInt8 = 0,
  name: String = "TestChannel"
) -> ChannelDTO {
  ChannelDTO(
    id: id,
    radioID: radioID,
    index: index,
    name: name,
    secret: Data(),
    isEnabled: true,
    lastMessageDate: Date(),
    unreadCount: 0,
    unreadMentionCount: 0,
    notificationLevel: .all,
    isPinned: false
  )
}

private func createTestMessage(
  contactID: UUID,
  radioID: UUID,
  timestamp: UInt32,
  createdAt: Date = Date(),
  direction: MessageDirection = .incoming,
  text: String = "Test message"
) -> MessageDTO {
  MessageDTO(
    id: UUID(),
    radioID: radioID,
    contactID: contactID,
    channelIndex: nil,
    text: text,
    timestamp: timestamp,
    createdAt: createdAt,
    direction: direction,
    status: .delivered,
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

private func createChannelMessage(
  radioID: UUID,
  channelIndex: UInt8,
  timestamp: UInt32,
  senderName: String = "Sender",
  text: String = "Test message"
) -> MessageDTO {
  MessageDTO(
    id: UUID(),
    radioID: radioID,
    contactID: nil,
    channelIndex: channelIndex,
    text: text,
    timestamp: timestamp,
    createdAt: Date(),
    direction: .incoming,
    status: .delivered,
    textType: .plain,
    ackCode: nil,
    pathLength: 0,
    snr: nil,
    senderKeyPrefix: nil,
    senderNodeName: senderName,
    isRead: false,
    replyToID: nil,
    roundTripTime: nil,
    heardRepeats: 0,
    retryAttempt: 0,
    maxRetryAttempts: 0
  )
}

/// A copy of `EnvInputs.default` with one formatting-relevant field flipped,
/// so `applyEnvInputs` sees a change and invalidates the formatted-text cache.
private func envInputsChangingAppearance() -> EnvInputs {
  let base = EnvInputs.default
  return EnvInputs(
    autoPlayGIFs: base.autoPlayGIFs,
    showIncomingPath: base.showIncomingPath,
    showIncomingHopCount: base.showIncomingHopCount,
    showIncomingRegion: base.showIncomingRegion,
    showIncomingHeardCount: base.showIncomingHeardCount,
    showIncomingSendTime: base.showIncomingSendTime,
    previewsEnabled: base.previewsEnabled,
    isHighContrast: base.isHighContrast,
    isDark: !base.isDark,
    mapBasemapIsDark: base.mapBasemapIsDark,
    showMapPreviews: base.showMapPreviews,
    isOffline: base.isOffline,
    currentUserName: base.currentUserName,
    themeID: base.themeID,
    contentSizeCategory: base.contentSizeCategory,
    preferredLanguageCode: base.preferredLanguageCode
  )
}

// MARK: - Pagination Tests

@Suite("ChatViewModel Pagination Tests")
@MainActor
struct ChatViewModelPaginationTests {
  @Test(arguments: [false, true], [false, true])
  func `deleting a loaded message keeps every older message reachable`(
    isChannel: Bool,
    includesHiddenReaction: Bool
  ) async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    let contact = createTestContact(radioID: radioID)
    let channel = createTestChannel(radioID: radioID)
    try await dataStore.saveContact(contact)
    try await dataStore.saveChannel(channel)
    let olderCount = 10
    let total = ChatCoordinator.pageSize + olderCount
    var messages: [MessageDTO] = []

    for index in 0..<total {
      let timestamp = UInt32(1_700_000_000 + index)
      var message = isChannel
        ? createChannelMessage(radioID: radioID, channelIndex: channel.index, timestamp: timestamp)
        : createTestMessage(contactID: contact.id, radioID: radioID, timestamp: timestamp)
      message.createdAt = Date(timeIntervalSince1970: TimeInterval(timestamp))
      message.text = "Message \(index + 1)"
      message.isRead = true
      if includesHiddenReaction, index == total - 2 {
        message.direction = .outgoing
        message.status = .sent
        let reactions = ReactionService()
        message.text = isChannel
          ? reactions.buildReactionText(emoji: "👍", targetSender: "Sender", targetText: "Message 1", targetTimestamp: 1)
          : reactions.buildDMReactionText(emoji: "👍", targetText: "Message 1", targetTimestamp: 1)
      }
      try await dataStore.saveMessage(message)
      messages.append(message)
    }
    let hiddenReactionID = includesHiddenReaction ? messages[total - 2].id : nil
    let initialVisibleIDs = messages.suffix(ChatCoordinator.pageSize).filter { $0.id != hiddenReactionID }.map(\.id)
    let remainingVisibleIDs = messages.dropLast().filter { $0.id != hiddenReactionID }.map(\.id)

    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(
      dataStore: { dataStore },
      connectionState: { .ready }
    ))
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)

    let loaded = if isChannel {
      await viewModel.primeInitialChannelMessages(for: channel, populateMode: .replace)
    } else {
      await viewModel.primeInitialMessages(for: contact, populateMode: .replace)
    }
    try #require(loaded)
    await coordinator.buildItemsTask?.value
    try #require(viewModel.messages.map(\.id) == initialVisibleIDs)

    let deleted = try #require(messages.last)
    await viewModel.deleteMessage(deleted)
    try #require(viewModel.errorMessage == nil)
    try #require(viewModel.messages.count == initialVisibleIDs.count - 1)

    await viewModel.loadOlderMessages()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.messages.contains { $0.id == messages[olderCount - 1].id })
    #expect(viewModel.messages.map(\.id) == remainingVisibleIDs)
    #expect(viewModel.items.map(\.id) == remainingVisibleIDs)
    #expect(viewModel.totalFetchedCount == total - 1)
    #expect(viewModel.hasMoreMessages == false)
    #expect(viewModel.errorMessage == nil)
  }

  @Test
  func `loadOlderMessages returns early without dataStore`() async {
    let viewModel = ChatViewModel()
    let radioID = UUID()
    let contactID = UUID()
    let contact = createTestContact(id: contactID, radioID: radioID)

    viewModel.currentContact = contact
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)

    // Without configuring dataStore, loadOlderMessages should return early
    await viewModel.loadOlderMessages()

    // No error should be set
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.messages.isEmpty)
  }

  /// Asserts `loadOlderMessages` returns with `isLoadingOlder == false` after
  /// prepending older messages. Production clears the spinner in
  /// `ChatTimeline.loadOlder` before reaction indexing; this path skips
  /// indexing because the reaction-service provider is nil. Seeds more than
  /// one page via `primeInitialMessages` so the pagination call has an older
  /// page left to prepend.
  @Test
  func `loadOlderMessages clears isLoadingOlder on the success path`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    let contactID = UUID()
    let contact = createTestContact(id: contactID, radioID: radioID)

    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(dataStore: { dataStore }))
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)

    // Seed one full initial page plus an older remainder so the pagination
    // fetch returns rows and proceeds past the prepend/buildItems block
    // where the early-clear lives.
    let total = ChatCoordinator.pageSize + 10
    for index in 0..<total {
      let message = createTestMessage(
        contactID: contactID,
        radioID: radioID,
        timestamp: UInt32(1000 + index)
      )
      try await dataStore.saveMessage(message)
    }

    #expect(await viewModel.primeInitialMessages(for: contact, populateMode: .replace), "Initial open must succeed")
    #expect(viewModel.messages.count == ChatCoordinator.pageSize)
    #expect(viewModel.isLoadingOlder == false)

    await viewModel.loadOlderMessages()

    #expect(viewModel.isLoadingOlder == false, "Pagination must release the spinner before returning")
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.errorBannerMessage == nil)
    #expect(viewModel.messages.count == total, "Pagination should have prepended the older page")
  }
}

// MARK: - Channel Pagination Tests

@Suite("ChatViewModel Channel Pagination Tests")
@MainActor
struct ChatViewModelChannelPaginationTests {
  @Test
  func `Opening a channel with more unread than one page loads the divider target`() async throws {
    // Unread past pageSize but under maxInitialPageSize: grow the first page so
    // the divider lands on the true first-unread row, not the oldest loaded.
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    let channelIndex: UInt8 = 0
    let total = 80
    let unread = 60
    #expect(unread > ChatCoordinator.pageSize, "Fixture must exceed one page to exercise the fix")

    let channel = ChannelDTO(
      id: UUID(),
      radioID: radioID,
      index: channelIndex,
      name: "Mesh HQ",
      secret: Data(),
      isEnabled: true,
      lastMessageDate: Date(),
      unreadCount: unread,
      unreadMentionCount: 0,
      notificationLevel: .all,
      isPinned: false
    )
    try await dataStore.saveChannel(channel)

    // Ascending timestamps → display order is oldest-first; the first unread row
    // sits at index total - unread.
    var idsOldestFirst: [UUID] = []
    for index in 0..<total {
      let message = createChannelMessage(
        radioID: radioID,
        channelIndex: channelIndex,
        timestamp: UInt32(1000 + index),
        senderName: "User\(index % 3)"
      )
      idsOldestFirst.append(message.id)
      try await dataStore.saveMessage(message)
    }
    let expectedDividerID = idsOldestFirst[total - unread]

    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(dataStore: { dataStore }))
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())

    // Match `ChatConversationView` init: the pushed DTO stages the open before
    // the load task runs; an unstaged open reads as already presented at the
    // bottom and bakes no divider.
    viewModel.timeline.stageOpen(.channel(channel))
    await viewModel.loadChannelMessages(for: channel, populateMode: .replace)

    #expect(viewModel.messages.count == ChatCoordinator.initialPageSize(unreadCount: unread),
            "Under the cap, initial load must fetch unread plus read context, not one page")
    #expect(viewModel.bake.newMessagesDividerMessageID == expectedDividerID,
            "Divider must land on the true first-unread message")
    #expect(viewModel.messages.contains { $0.id == expectedDividerID },
            "Divider target must be within the loaded messages")
    #expect(viewModel.messages.contains { $0.id == idsOldestFirst[total - 1] },
            "Newest message must still be loaded")
  }

  @Test
  func `Opening a channel with unread past the initial-page cap loads the newest window only`() async throws {
    // Past the cap only the newest window loads. The divider clamps to the oldest
    // loaded row and stays there; remaining unread sits above it after loadOlder.
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    let channelIndex: UInt8 = 0
    let total = ChatCoordinator.maxInitialPageSize + 100
    let unread = ChatCoordinator.maxInitialPageSize + 50
    #expect(unread > ChatCoordinator.maxInitialPageSize)

    let channel = ChannelDTO(
      id: UUID(),
      radioID: radioID,
      index: channelIndex,
      name: "Public Channel",
      secret: Data(),
      isEnabled: true,
      lastMessageDate: Date(),
      unreadCount: unread,
      unreadMentionCount: 0,
      notificationLevel: .all,
      isPinned: false
    )
    try await dataStore.saveChannel(channel)

    var idsOldestFirst: [UUID] = []
    for index in 0..<total {
      let message = createChannelMessage(
        radioID: radioID,
        channelIndex: channelIndex,
        timestamp: UInt32(1000 + index),
        senderName: "MM:\(index)"
      )
      idsOldestFirst.append(message.id)
      try await dataStore.saveMessage(message)
    }
    let trueFirstUnreadID = idsOldestFirst[total - unread]
    let oldestLoadedID = idsOldestFirst[total - ChatCoordinator.maxInitialPageSize]
    let newestID = idsOldestFirst[total - 1]

    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(dataStore: { dataStore }))
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())
    viewModel.timeline.stageOpen(.channel(channel))
    await viewModel.loadChannelMessages(for: channel, populateMode: .replace)

    #expect(viewModel.messages.count == ChatCoordinator.maxInitialPageSize)
    #expect(!viewModel.messages.contains { $0.id == trueFirstUnreadID })
    #expect(viewModel.messages.contains { $0.id == newestID })
    #expect(viewModel.bake.newMessagesDividerMessageID == oldestLoadedID)
    #expect(viewModel.hasMoreMessages)
  }

  @Test
  func `Switching from a channel to a DM clears the channel axis so an incoming channel message is not admitted into the open DM`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    let radioID = UUID()
    let channelIndex: UInt8 = 1
    let contactID = UUID()

    let viewModel = ChatViewModel()
    viewModel.configureForTesting(dependencies: .testDefaults(dataStore: { dataStore }))
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())

    let channel = createTestChannel(radioID: radioID, index: channelIndex, name: "General")
    let contact = createTestContact(id: contactID, radioID: radioID)

    // Open the channel, then switch to the DM. loadMessages(for:) must clear currentChannel.
    await viewModel.loadChannelMessages(for: channel, populateMode: .replace)
    #expect(viewModel.currentChannel?.index == channelIndex)

    await viewModel.loadMessages(for: contact, populateMode: .replace)
    #expect(viewModel.currentChannel == nil, "Loading a DM must clear the channel axis")
    #expect(viewModel.currentContact?.id == contactID)

    let baselineCount = viewModel.messages.count

    // A channel message for the channel that was just open must not enter the open DM.
    let channelMessage = createChannelMessage(
      radioID: radioID,
      channelIndex: channelIndex,
      timestamp: 2000
    )
    let scope = ReceiveScope(radioID: radioID, link: .init(), partition: .init())
    await viewModel.handle(.channelMessageReceived(message: channelMessage, channelIndex: channelIndex, scope: scope))

    #expect(viewModel.messages.count == baselineCount,
            "An incoming channel message must not be admitted into the open DM after the axis switch")
  }
}

// MARK: - Display Items Tests

@Suite("ChatViewModel Display Items Pagination Tests")
@MainActor
struct ChatViewModelDisplayItemsPaginationTests {
  @Test
  func `Display items are rebuilt after loading older messages`() async {
    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)

    // Start with some messages
    let radioID = UUID()
    let contactID = UUID()

    let messages = (0..<5).map { index in
      createTestMessage(
        contactID: contactID,
        radioID: radioID,
        timestamp: UInt32(1000 + index)
      )
    }

    coordinator.replaceAllForTesting(messages)
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.items.count == 5)

    // Add more messages (simulating loadOlderMessages prepend)
    let olderMessages = (0..<3).map { index in
      createTestMessage(
        contactID: contactID,
        radioID: radioID,
        timestamp: UInt32(900 + index)
      )
    }

    coordinator.prepend(olderMessages)
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.items.count == 8)
  }

  @Test
  func `Formatted-text cache covers the timeline and persists across pagination`() async {
    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)
    let radioID = UUID()
    let contactID = UUID()

    let messages = (0..<5).map { index in
      createTestMessage(contactID: contactID, radioID: radioID, timestamp: UInt32(1000 + index), text: "Message \(index)")
    }
    coordinator.replaceAllForTesting(messages)
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.bake.formattedTextCache.count == 5, "Every built row should be memoized")
    let cachedText = viewModel.bake.formattedTextCache[messages[0].id]?.text

    let older = (0..<3).map { index in
      createTestMessage(contactID: contactID, radioID: radioID, timestamp: UInt32(900 + index), text: "Older \(index)")
    }
    coordinator.prepend(older)
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.bake.formattedTextCache.count == 8, "Cache grows to cover the prepended page")
    #expect(viewModel.bake.formattedTextCache[messages[0].id]?.text == cachedText,
            "An already-formatted row keeps its cached value across the pagination rebuild")
  }

  @Test
  func `Changing env inputs clears the formatted-text cache`() {
    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)

    // Empty timeline: applyEnvInputs clears the cache and returns before any
    // rebuild, so the clear is observable in isolation.
    viewModel.bake.formattedTextCache[UUID()] = (text: AttributedString("stale"), mapCoordinate: nil, firstURL: nil)
    #expect(viewModel.bake.formattedTextCache.isEmpty == false)

    viewModel.applyEnvInputs(envInputsChangingAppearance())

    #expect(viewModel.bake.formattedTextCache.isEmpty, "An appearance change must invalidate every cached row")
  }

  @Test
  func `buildItems prunes cache entries for messages no longer in the timeline`() async {
    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)
    let radioID = UUID()
    let contactID = UUID()

    let messages = (0..<5).map { index in
      createTestMessage(contactID: contactID, radioID: radioID, timestamp: UInt32(1000 + index))
    }
    coordinator.replaceAllForTesting(messages)
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value
    #expect(viewModel.bake.formattedTextCache.count == 5)

    // Switch conversations: fewer messages than the cache holds triggers the prune.
    coordinator.replaceAllForTesting([messages[0], messages[1]])
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    #expect(viewModel.bake.formattedTextCache.count == 2, "Stale entries are pruned to the current timeline")
    #expect(viewModel.bake.formattedTextCache[messages[4].id] == nil)
  }

  @Test
  func `Message lookup by ID works after pagination`() async {
    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)
    let radioID = UUID()
    let contactID = UUID()

    let message1 = createTestMessage(contactID: contactID, radioID: radioID, timestamp: 1000)
    let message2 = createTestMessage(contactID: contactID, radioID: radioID, timestamp: 1001)

    coordinator.replaceAllForTesting([message1, message2])
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    // Lookup should work
    #expect(viewModel.items.count == 2)
    let foundMessage = viewModel.message(for: viewModel.items[0])
    #expect(foundMessage?.id == message1.id)
  }
}

// MARK: - Cross-Boundary Reordering Tests

@Suite("Same-Sender Cluster Reordering Across Page Boundaries")
@MainActor
struct CrossBoundaryReorderingTests {
  @Test
  func `Reordering fixes same-sender cluster split across pagination boundary`() {
    // Scenario: Sender sends msg1 (t=100), msg2 (t=101), msg3 (t=102) rapidly.
    // Mesh delivers them out of order: msg3, msg1, msg2.
    // msg3 ends up on page 2 (older), msg1 and msg2 on page 1 (newer).
    //
    // Each page is reordered independently, but the cross-boundary cluster
    // (msg3 on page 2, msg1+msg2 on page 1) is NOT reordered until merge.

    let radioID = UUID()
    let contactID = UUID()
    let base = Date(timeIntervalSince1970: 1_000_000)

    // Page 2 (older, loaded second via loadOlderMessages): msg3 arrived first
    let msg3 = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 102,
      createdAt: base.addingTimeInterval(0), // received first
      text: "msg3"
    )

    // Page 1 (newer, loaded first): msg1 and msg2 arrived later
    let msg1 = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 100,
      createdAt: base.addingTimeInterval(2), // received second
      text: "msg1"
    )
    let msg2 = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 101,
      createdAt: base.addingTimeInterval(3), // received third
      text: "msg2"
    )

    // Simulate independent per-page reordering (as production does)
    let page2Reordered = MessageDTO.reorderSameSenderClusters([msg3]) // single msg, no-op
    let page1Reordered = MessageDTO.reorderSameSenderClusters([msg1, msg2]) // already ordered

    // Merge: prepend older page
    var merged = page2Reordered
    merged.append(contentsOf: page1Reordered)

    // Without cross-boundary reordering: msg3, msg1, msg2 (receive order at boundary)
    #expect(merged.map(\.text) == ["msg3", "msg1", "msg2"])

    // After re-running reorderSameSenderClusters on the full merged array
    let fixed = MessageDTO.reorderSameSenderClusters(merged)

    // All three are from the same sender (DM, same direction), within 5s window,
    // so they're reordered by sender timestamp: msg1, msg2, msg3
    #expect(fixed.map(\.text) == ["msg1", "msg2", "msg3"])
  }

  @Test
  func `Reordering does not merge clusters beyond the 5-second window`() {
    let radioID = UUID()
    let contactID = UUID()
    let base = Date(timeIntervalSince1970: 1_000_000)

    // Page 2 message: received well before the page 1 messages (>5s gap)
    let oldMsg = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 100,
      createdAt: base.addingTimeInterval(0),
      text: "old"
    )

    // Page 1 messages: received 10 seconds later
    let newMsg1 = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 99, // earlier sender timestamp but later receive
      createdAt: base.addingTimeInterval(10),
      text: "new1"
    )
    let newMsg2 = createTestMessage(
      contactID: contactID,
      radioID: radioID,
      timestamp: 102,
      createdAt: base.addingTimeInterval(11),
      text: "new2"
    )

    // Merge: prepend older page
    var merged = [oldMsg]
    merged.append(contentsOf: [newMsg1, newMsg2])

    let result = MessageDTO.reorderSameSenderClusters(merged)

    // The 10-second gap between oldMsg and newMsg1 exceeds the 5s window,
    // so they should NOT be clustered — order stays as-is
    #expect(result.map(\.text) == ["old", "new1", "new2"])
  }
}

// MARK: - Channel Sender Registration (Pagination Regression)

@Suite("ChatViewModel Channel Sender Registration")
@MainActor
struct ChatViewModelChannelSenderRegistrationTests {
  @Test
  func `addChannelSenderIfNew inserts synthetic sender and records timestamp`() {
    let viewModel = ChatViewModel()
    let radioID = UUID()

    viewModel.addChannelSenderIfNew("Alice", radioID: radioID, timestamp: 1000)

    #expect(viewModel.channelSenderNames.contains("Alice"))
    #expect(viewModel.channelSenders.count == 1)
    #expect(viewModel.channelSenderOrder["Alice"] == 1000)
  }

  @Test
  func `addChannelSenderIfNew max-merges timestamps for the same sender`() {
    let viewModel = ChatViewModel()
    let radioID = UUID()

    viewModel.addChannelSenderIfNew("Alice", radioID: radioID, timestamp: 1000)
    viewModel.addChannelSenderIfNew("Alice", radioID: radioID, timestamp: 500)

    // Older message arriving after a newer one must not lower the recency stamp.
    #expect(viewModel.channelSenderOrder["Alice"] == 1000)
    #expect(viewModel.channelSenders.count == 1)
  }

  @Test
  func `addChannelSenderIfNew skips synthetic for known contacts but still records order`() {
    let viewModel = ChatViewModel()
    let radioID = UUID()
    viewModel.contactNameSet = ["Bob"]

    viewModel.addChannelSenderIfNew("Bob", radioID: radioID, timestamp: 1500)

    #expect(viewModel.channelSenders.isEmpty, "No synthetic for a known contact")
    #expect(viewModel.channelSenderNames.contains("Bob") == false)
    #expect(viewModel.channelSenderOrder["Bob"] == 1500, "Order tracks all senders for mention recency")
  }

  @Test
  func `addChannelSenderIfNew rejects empty and oversized names`() {
    let viewModel = ChatViewModel()
    let radioID = UUID()
    let tooLong = String(repeating: "x", count: 129)

    viewModel.addChannelSenderIfNew("   ", radioID: radioID, timestamp: 1)
    viewModel.addChannelSenderIfNew("", radioID: radioID, timestamp: 1)
    viewModel.addChannelSenderIfNew(tooLong, radioID: radioID, timestamp: 1)

    #expect(viewModel.channelSenders.isEmpty)
    #expect(viewModel.channelSenderOrder.isEmpty)
  }

  @Test
  func `Pagination registration: older-page senders join channelSenderNames and channelSenderOrder`() {
    // Simulates the loadOlderMessages call site: live receive registers
    // recent senders first, then a paginated older page registers earlier
    // senders. After both steps, the mention picker must see all senders
    // and the order map must reflect each sender's own timestamp.
    let viewModel = ChatViewModel()
    let radioID = UUID()

    // Live-receive: senders A and B on the current page
    viewModel.addChannelSenderIfNew("A", radioID: radioID, timestamp: 2000)
    viewModel.addChannelSenderIfNew("B", radioID: radioID, timestamp: 2100)

    // Pagination: older page reveals senders C and D, plus another
    // A message from earlier
    viewModel.addChannelSenderIfNew("C", radioID: radioID, timestamp: 500)
    viewModel.addChannelSenderIfNew("D", radioID: radioID, timestamp: 600)
    viewModel.addChannelSenderIfNew("A", radioID: radioID, timestamp: 100)

    #expect(viewModel.channelSenderNames == ["A", "B", "C", "D"])
    #expect(viewModel.channelSenders.count == 4)
    #expect(viewModel.channelSenderOrder["A"] == 2000, "A keeps its live recency, not the older one")
    #expect(viewModel.channelSenderOrder["B"] == 2100)
    #expect(viewModel.channelSenderOrder["C"] == 500)
    #expect(viewModel.channelSenderOrder["D"] == 600)
  }

  @Test
  func `isOffline toggle preserves formattedTextCache while showMapPreviews toggle still rebakes`() async {
    func makeEnv(showMapPreviews: Bool, isOffline: Bool) -> EnvInputs {
      EnvInputs(
        autoPlayGIFs: EnvInputs.default.autoPlayGIFs,
        showIncomingPath: EnvInputs.default.showIncomingPath,
        showIncomingHopCount: EnvInputs.default.showIncomingHopCount,
        showIncomingRegion: EnvInputs.default.showIncomingRegion,
        showIncomingHeardCount: EnvInputs.default.showIncomingHeardCount,
        showIncomingSendTime: EnvInputs.default.showIncomingSendTime,
        previewsEnabled: EnvInputs.default.previewsEnabled,
        isHighContrast: EnvInputs.default.isHighContrast,
        isDark: EnvInputs.default.isDark,
        mapBasemapIsDark: EnvInputs.default.mapBasemapIsDark,
        showMapPreviews: showMapPreviews,
        isOffline: isOffline,
        currentUserName: EnvInputs.default.currentUserName,
        themeID: EnvInputs.default.themeID,
        contentSizeCategory: EnvInputs.default.contentSizeCategory,
        preferredLanguageCode: EnvInputs.default.preferredLanguageCode
      )
    }

    let viewModel = ChatViewModel()
    let coordinator = ChatCoordinator.makeForTesting()
    viewModel.bindCoordinatorForTesting(coordinator)
    viewModel.applyEnvInputs(makeEnv(showMapPreviews: false, isOffline: false))
    let message = createTestMessage(
      contactID: UUID(),
      radioID: UUID(),
      timestamp: 1000,
      text: "at 37.7749, -122.4194"
    )
    coordinator.replaceAllForTesting([message])
    viewModel.buildItems()
    await coordinator.buildItemsTask?.value

    let cachedBefore = viewModel.bake.formattedTextCache[message.id]?.text
    let versionBefore = coordinator.renderStateID
    #expect(viewModel.bake.mapPreviewRequestIndex.isEmpty)

    viewModel.applyEnvInputs(makeEnv(showMapPreviews: false, isOffline: true))
    await coordinator.buildItemsTask?.value

    #expect(viewModel.bake.formattedTextCache[message.id]?.text == cachedBefore)
    let versionAfterOffline = coordinator.renderStateID
    #expect(versionAfterOffline == versionBefore, "empty mapPreviewRequestIndex should skip offline rebake")

    viewModel.applyEnvInputs(makeEnv(showMapPreviews: true, isOffline: true))
    await coordinator.buildItemsTask?.value
    #expect(coordinator.renderStateID > versionAfterOffline, "toggling showMapPreviews true must rebake")
    #expect(viewModel.bake.formattedTextCache[message.id]?.text == cachedBefore)
    #expect(!viewModel.bake.mapPreviewRequestIndex.isEmpty)

    viewModel.applyEnvInputs(makeEnv(showMapPreviews: false, isOffline: true))
    await coordinator.buildItemsTask?.value
    #expect(viewModel.bake.mapPreviewRequestIndex.isEmpty)
  }
}
