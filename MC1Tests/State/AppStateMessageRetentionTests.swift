import Foundation
@testable import MC1
@testable import MC1Services
import os
import Testing
import UserNotifications

@Suite("AppState message retention")
@MainActor
struct AppStateMessageRetentionTests {
  private enum FaultError: Error {
    case injected
  }

  private func makeFixture() throws -> (appState: AppState, defaults: UserDefaults, suiteName: String) {
    let suiteName = "AppStateMessageRetentionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container, defaults: defaults)
    manager.testLastConnectedDeviceID = UUID()
    let appState = AppState(
      modelContainer: container,
      defaults: defaults,
      injectedConnectionManager: manager
    )
    return (appState, defaults, suiteName)
  }

  private func makeContact(
    radioID: UUID,
    publicKey: Data,
    name: String,
    lastMessageDate: Date,
    unreadCount: Int
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: publicKey,
      name: name,
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: lastMessageDate,
      unreadCount: unreadCount
    )
  }

  private func makeDirectMessage(
    radioID: UUID,
    contactID: UUID,
    text: String,
    createdAt: Date,
    direction: MessageDirection = .incoming
  ) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: contactID,
      channelIndex: nil,
      text: text,
      timestamp: UInt32(createdAt.timeIntervalSince1970),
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

  @Test
  func `applyMessageRetentionPeriod prunes offline, evicts only affected coordinators, updates badge and notifications`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let oldDate = now.addingTimeInterval(-10 * 86400)
    let freshDate = now.addingTimeInterval(-3600)
    let store = appState.connectionManager.persistenceStore

    let affectedContact = makeContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x10, count: 32),
      name: "Affected",
      lastMessageDate: oldDate,
      unreadCount: 1
    )
    let unaffectedContact = makeContact(
      radioID: radioID,
      publicKey: Data(repeating: 0x20, count: 32),
      name: "Unaffected",
      lastMessageDate: freshDate,
      unreadCount: 3
    )
    try await store.saveContact(affectedContact)
    try await store.saveContact(unaffectedContact)

    let oldMsg = makeDirectMessage(
      radioID: radioID,
      contactID: affectedContact.id,
      text: "expired",
      createdAt: oldDate,
      direction: .incoming
    )
    let freshMsg = makeDirectMessage(
      radioID: radioID,
      contactID: unaffectedContact.id,
      text: "fresh",
      createdAt: freshDate,
      direction: .incoming
    )
    try await store.saveMessage(oldMsg)
    try await store.saveMessage(freshMsg)

    let registry = try #require(appState.ensureChatCoordinatorRegistry())
    let affectedID = ChatConversationID.dm(radioID: radioID, contactID: affectedContact.id)
    let unaffectedID = ChatConversationID.dm(radioID: radioID, contactID: unaffectedContact.id)
    _ = registry.coordinator(for: affectedID)
    _ = registry.coordinator(for: unaffectedID)

    let removedIdentifiers = OSAllocatedUnfairLock(initialState: [String]())
    let recordedBadges = OSAllocatedUnfairLock(initialState: [Int]())
    let deliveredRequest = UNNotificationRequest(
      identifier: oldMsg.id.uuidString,
      content: {
        let content = UNMutableNotificationContent()
        content.userInfo = ["messageID": oldMsg.id.uuidString]
        return content
      }(),
      trigger: nil
    )
    let systemOps = NotificationService.SystemOperations(
      setBadgeCount: { count in recordedBadges.withLock { $0.append(count) } },
      deliveredRequests: { [deliveredRequest] },
      removeDeliveredNotifications: { ids in removedIdentifiers.withLock { $0.append(contentsOf: ids) } }
    )

    defaults.set(radioID.uuidString, forKey: PersistenceKeys.lastConnectedRadioID)

    let initialServicesVersion = appState.servicesVersion
    let initialPrunedVersion = appState.messagesPrunedVersion

    let result = try await appState.applyMessageRetentionPeriod(
      .sevenDays,
      now: now,
      systemOperations: systemOps
    )

    #expect(result.deletedMessages == 1)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)
    #expect(appState.messagesPrunedVersion == initialPrunedVersion + 1)
    #expect(appState.servicesVersion == initialServicesVersion)
    #expect(appState.lastMessagePruneScope == MessageRetentionPruneScope(result: result))
    #expect(registry.existingCoordinator(for: affectedID) == nil)
    #expect(registry.existingCoordinator(for: unaffectedID) != nil)
    #expect(removedIdentifiers.withLock { $0 } == [oldMsg.id.uuidString])
    #expect(recordedBadges.withLock { $0 }.last == 3)
    #expect(appState.isApplyingMessageRetention == false)

    defaults.removeObject(forKey: PersistenceKeys.lastConnectedRadioID)
    await appState.handleMessagesPruned(result, systemOperations: systemOps)
    #expect(recordedBadges.withLock { $0 }.last == 0)
  }

  @Test
  func `failed prune keeps prior retention preference unchanged`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    defaults.set(MessageRetentionPeriod.thirtyDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    let store = appState.connectionManager.persistenceStore
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "old",
      createdAt: now.addingTimeInterval(-10 * 86400)
    ))

    await store.setPruneMessagesFaultInjection { throw FaultError.injected }
    await #expect(throws: FaultError.self) {
      try await appState.applyMessageRetentionPeriod(.sevenDays, now: now)
    }
    await store.setPruneMessagesFaultInjection(nil)

    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 30)
    #expect(appState.isApplyingMessageRetention == false)
  }

  @Test
  func `performMessageRetentionPrune prunes expired rows, enforces cooldown, skips forever, and drains on backup import`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let store = appState.connectionManager.persistenceStore
    let radioID = UUID()
    let contactID = UUID()
    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "expired",
      createdAt: now.addingTimeInterval(-10 * 86400)
    ))
    let freshMsg = makeDirectMessage(
      radioID: radioID,
      contactID: contactID,
      text: "fresh",
      createdAt: now.addingTimeInterval(-3600)
    )
    try await store.saveMessage(freshMsg)

    defaults.set(MessageRetentionPeriod.forever.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    #expect(appState.performMessageRetentionPrune(now: now) == nil)

    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let gate = AsyncTestGate()
    let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
    appState.messageRetentionPruneTask = Task {
      await gate.wait()
      if Task.isCancelled {
        cancelledFlag.withLock { $0 = true }
      }
    }
    let backupWaiter = Task { @MainActor in
      await appState.beginBackupImport()
    }
    try await waitUntil("backup import marks active") { appState.isBackupImportActive }
    #expect(appState.performMessageRetentionPrune(now: now) == nil)
    await gate.open()
    await backupWaiter.value
    #expect(cancelledFlag.withLock { $0 } == true)
    appState.messageRetentionPruneTask = nil
    appState.endBackupImport()

    let initialPrunedVersion = appState.messagesPrunedVersion
    let firstTask = try #require(appState.performMessageRetentionPrune(now: now))
    await firstTask.value
    #expect(appState.messagesPrunedVersion == initialPrunedVersion + 1)
    let remaining = try await store.fetchMessages(contactID: contactID, limit: 100, offset: 0)
    #expect(remaining.map(\.id) == [freshMsg.id])

    #expect(appState.performMessageRetentionPrune(now: now.addingTimeInterval(1800)) == nil)

    let secondTask = try #require(appState.performMessageRetentionPrune(now: now.addingTimeInterval(3601)))
    await secondTask.value
  }

  @Test
  func `setMessageRetentionPeriod lengthening to a finite period cancels in-flight prune without wedging future prunes`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let store = appState.connectionManager.persistenceStore
    let radioID = UUID()
    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "ten days old",
      createdAt: now.addingTimeInterval(-10 * 86400)
    ))

    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    let firstTask = try #require(appState.performMessageRetentionPrune(now: now))
    appState.setMessageRetentionPeriod(.thirtyDays)
    await firstTask.value

    #expect(appState.messageRetentionPruneTask == nil)
    #expect(appState.messageRetentionPruneTaskID == nil)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 30)

    let nextTask = try #require(appState.performMessageRetentionPrune(now: now.addingTimeInterval(60)))
    await nextTask.value
    #expect(appState.messageRetentionPruneTask == nil)
  }

  @Test
  func `multi-batch fault reconciles committed deletions on apply and leaves perform cooldown unset`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let store = appState.connectionManager.persistenceStore
    let radioID = UUID()
    let contactID = UUID()

    for idx in 0..<550 {
      try await store.saveMessage(makeDirectMessage(
        radioID: radioID,
        contactID: contactID,
        text: "apply batch \(idx)",
        createdAt: now.addingTimeInterval(-Double(10 * 86400 + idx))
      ))
    }

    let registry = try #require(appState.ensureChatCoordinatorRegistry())
    let convID = ChatConversationID.dm(radioID: radioID, contactID: contactID)
    _ = registry.coordinator(for: convID)
    defaults.set(MessageRetentionPeriod.thirtyDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let applyAttempts = OSAllocatedUnfairLock(initialState: 0)
    await store.setPruneMessagesFaultInjection {
      let count = applyAttempts.withLock { value in
        value += 1
        return value
      }
      if count == 2 { throw FaultError.injected }
    }

    let versionBeforeApply = appState.messagesPrunedVersion
    await #expect(throws: FaultError.self) {
      try await appState.applyMessageRetentionPeriod(.sevenDays, now: now)
    }
    await store.setPruneMessagesFaultInjection(nil)

    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 30)
    #expect(appState.messagesPrunedVersion == versionBeforeApply + 1)
    #expect(registry.existingCoordinator(for: convID) == nil)
    #expect(try await store.fetchMessages(contactID: contactID, limit: 1000, offset: 0).count == 50)

    for idx in 0..<500 {
      try await store.saveMessage(makeDirectMessage(
        radioID: radioID,
        contactID: contactID,
        text: "perform batch \(idx)",
        createdAt: now.addingTimeInterval(-Double(10 * 86400 + idx))
      ))
    }
    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let performAttempts = OSAllocatedUnfairLock(initialState: 0)
    await store.setPruneMessagesFaultInjection {
      let count = performAttempts.withLock { value in
        value += 1
        return value
      }
      if count == 2 { throw FaultError.injected }
    }

    let versionBeforePerform = appState.messagesPrunedVersion
    let faultedTask = try #require(appState.performMessageRetentionPrune(now: now))
    await faultedTask.value
    await store.setPruneMessagesFaultInjection(nil)

    #expect(appState.messagesPrunedVersion == versionBeforePerform + 1)
    #expect(appState.lastMessageRetentionPruneAt == nil)

    let retryTask = try #require(appState.performMessageRetentionPrune(now: now.addingTimeInterval(60)))
    await retryTask.value
    #expect(try await store.fetchMessages(contactID: contactID, limit: 1000, offset: 0).isEmpty)
  }

  @Test
  func `superseding an in-flight apply with setMessageRetentionPeriod(.forever) prevents stale overwrite`() async throws {
    let (appState, defaults, suiteName) = try makeFixture()
    defer {
      appState.shutdown()
      defaults.removePersistentDomain(forName: suiteName)
    }

    let store = appState.connectionManager.persistenceStore
    let radioID = UUID()
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    try await store.saveMessage(makeDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "old",
      createdAt: now.addingTimeInterval(-10 * 86400)
    ))

    let gate = AsyncTestGate()
    appState.messageRetentionPruneTask = Task {
      await gate.wait()
    }

    let applyTask = Task {
      try await appState.applyMessageRetentionPeriod(.oneDay, now: now)
    }
    try await waitUntil("applyMessageRetentionPeriod starts") {
      appState.isApplyingMessageRetention
    }
    appState.setMessageRetentionPeriod(.forever)
    await gate.open()

    let result = try await applyTask.value
    #expect(!result.didDeleteAny)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == MessageRetentionPeriod.forever.rawValue)
    #expect(try await store.countMessagesOlderThan(now) == 1)
  }
}

private actor AsyncTestGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func open() {
    isOpen = true
    let current = waiters
    waiters.removeAll()
    for waiter in current {
      waiter.resume()
    }
  }

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }
}
