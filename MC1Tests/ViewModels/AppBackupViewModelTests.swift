import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@Suite("AppBackupViewModel — export success handling")
@MainActor
struct AppBackupViewModelExportTests {
  private func makeViewModel() throws -> AppBackupViewModel {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    return AppBackupViewModel(connectionManager: manager)
  }

  private func sampleManifest(messages: Int = 3, contacts: Int = 2) -> BackupManifest {
    BackupManifest(contactCount: contacts, messageCount: messages)
  }

  @Test
  func `handleExportResult(.success) promotes pending to success`() throws {
    let vm = try makeViewModel()
    let manifest = sampleManifest()
    vm.exportState = .pending(AppBackupViewModel.PendingExport(
      data: Data(repeating: 0xAB, count: 128),
      manifest: manifest
    ))

    let saveURL = URL(fileURLWithPath: "/tmp/MC1-backup-2026-04-19.mc1backup")
    vm.handleExportResult(.success(saveURL))

    #expect(vm.pendingExport == nil)
    #expect(vm.exportSummary != nil)
    #expect(vm.exportSummary?.filename == "MC1-backup-2026-04-19.mc1backup")
    #expect(vm.exportSummary?.byteCount == 128)
    #expect(vm.exportSummary?.manifest.messageCount == 3)
    #expect(vm.exportSummary?.manifest.contactCount == 2)
    #expect(vm.errorMessage == nil)
  }

  @Test
  func `handleExportResult(.failure(userCancelled)) returns to idle without errorMessage`() throws {
    let vm = try makeViewModel()
    vm.exportState = .pending(AppBackupViewModel.PendingExport(
      data: Data([0x01]),
      manifest: sampleManifest()
    ))
    vm.handleExportResult(.failure(CocoaError(.userCancelled)))

    #expect(vm.pendingExport == nil)
    #expect(vm.exportSummary == nil)
    #expect(vm.errorMessage == nil)
  }

  @Test
  func `handleExportResult(.failure(other)) surfaces errorMessage`() throws {
    let vm = try makeViewModel()
    vm.exportState = .pending(AppBackupViewModel.PendingExport(
      data: Data([0x01]),
      manifest: sampleManifest()
    ))
    let saveError = NSError(domain: NSPOSIXErrorDomain, code: 28) // ENOSPC

    vm.handleExportResult(.failure(saveError))

    #expect(vm.pendingExport == nil)
    #expect(vm.exportSummary == nil)
    #expect(vm.errorMessage != nil)
  }

  @Test
  func `handleExportResult(.success) with no pending export is a no-op`() throws {
    let vm = try makeViewModel()
    #expect(vm.pendingExport == nil)

    vm.handleExportResult(.success(URL(fileURLWithPath: "/tmp/x.mc1backup")))

    #expect(vm.exportSummary == nil)
    #expect(vm.errorMessage == nil)
  }

  @Test
  func `dismissExportSuccess clears the summary`() throws {
    let vm = try makeViewModel()
    vm.exportState = .success(AppBackupViewModel.ExportSuccessSummary(
      filename: "x.mc1backup",
      byteCount: 1,
      manifest: sampleManifest()
    ))

    vm.dismissExportSuccess()

    #expect(vm.exportSummary == nil)
  }
}

@Suite("App Backup")
@MainActor
struct AppBackupViewModelTests {
  @Test
  func `Import picker cancellation does not surface an error`() throws {
    let viewModel = try makeViewModel()

    viewModel.handleFileSelected(result: .failure(CocoaError(.userCancelled)))

    #expect(viewModel.errorMessage == nil)
  }

  @Test
  func `Readable backup URLs load even when no security scope is granted`() async throws {
    let viewModel = try makeViewModel()
    let backupURL = try makeReadableBackupURL()

    viewModel.loadAndParseBackup(from: backupURL)

    try await waitUntil("Backup preview never loaded") {
      viewModel.previewEnvelope != nil || viewModel.errorMessage != nil
    }

    let previewEnvelope = try #require(viewModel.previewEnvelope)
    #expect(viewModel.errorMessage == nil)
    #expect(previewEnvelope.manifest == BackupManifest())
  }

  @Test
  func `Export uses the active services store when one is available`() async throws {
    let manager = try ConnectionManager(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let radioID = UUID()
    let services = try ServiceContainer(
      session: MeshCoreSession(transport: MockTransport()),
      dataStore: manager.persistenceStore,
      radioID: radioID
    )
    try await services.dataStore.saveContact(
      ContactDTO(
        id: UUID(),
        radioID: radioID,
        publicKey: Data(repeating: 0xAB, count: 32),
        name: "Backed Up Contact",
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
        lastMessageDate: nil,
        unreadCount: 0
      )
    )
    manager.setTestState(services: services)

    let viewModel = AppBackupViewModel(connectionManager: manager)
    viewModel.performExport()

    try await waitUntil("Backup export never completed") {
      viewModel.pendingExport != nil || viewModel.errorMessage != nil
    }

    let pending = try #require(viewModel.pendingExport)
    let envelope = try parseBackup(data: pending.data)
    #expect(viewModel.errorMessage == nil)
    #expect(envelope.contacts.count == 1)
    #expect(envelope.contacts.first?.name == "Backed Up Contact")
  }

  @Test
  func `performImport aborts and dismisses when the radio is connected`() throws {
    // The VM's `connectionManager` is private, so drive connection state on the manager
    // before constructing the VM, using the existing test seam.
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    manager.setTestState(connectionState: .ready)
    let vm = AppBackupViewModel(connectionManager: manager)
    let envelope = AppBackupEnvelope(appVersion: "test", appBuild: "1", manifest: BackupManifest())
    vm.importState = .preview(envelope)
    vm.performImport()
    // Aborted: no import ran and the sheet was dismissed back to idle.
    #expect(vm.previewEnvelope == nil)
    if case .importing = vm.importState { Issue.record("import ran while connected") }
  }

  @Test
  func `performImport writes through the process persistence store`() async throws {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    let radioID = UUID()
    let publicKey = Data(repeating: 0x51, count: 32)
    try await manager.persistenceStore.saveContact(
      makeContact(
        radioID: radioID,
        publicKey: publicKey,
        nickname: nil,
        isBlocked: false,
        unreadCount: 0
      )
    )

    let vm = AppBackupViewModel(connectionManager: manager)
    vm.importState = .preview(
      AppBackupEnvelope(
        appVersion: "test",
        appBuild: "1",
        contacts: [
          makeContact(
            radioID: radioID,
            publicKey: publicKey,
            nickname: "Field Ops",
            isBlocked: true,
            unreadCount: 7
          )
        ]
      )
    )
    vm.performImport()

    try await waitUntil("Import never completed") {
      switch vm.importState {
      case .success, .failed, .cancelled: true
      default: false
      }
    }

    guard case .success = vm.importState else {
      Issue.record("import did not succeed: \(String(describing: vm.importState))")
      return
    }

    let after = try #require(
      await manager.persistenceStore.fetchContact(radioID: radioID, publicKey: publicKey)
    )
    #expect(after.nickname == "Field Ops")
    #expect(after.isBlocked == true)
    #expect(after.unreadCount == 7)
  }

  private func makeViewModel() throws -> AppBackupViewModel {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    return AppBackupViewModel(connectionManager: manager)
  }

  private func makeContact(
    radioID: UUID,
    publicKey: Data,
    nickname: String?,
    isBlocked: Bool,
    unreadCount: Int
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(),
      radioID: radioID,
      publicKey: publicKey,
      name: "Alice",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nickname,
      isBlocked: isBlocked,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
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

  private func makeReadableBackupURL() throws -> URL {
    let envelope = AppBackupEnvelope(
      appVersion: "test",
      appBuild: "1",
      manifest: BackupManifest()
    )
    let jsonData = try makeBackupJSONEncoder().encode(envelope)
    let compressed = try jsonData.zlibCompressed()
    let encodedData = compressed.base64EncodedString()
    return try #require(URL(string: "data:application/octet-stream;base64,\(encodedData)"))
  }

  @Test
  func `presentPreview counts expired messages and switches Keep Messages to Forever before import`() async throws {
    let suiteName = "AppBackupViewModelTests.retention.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    var beganCount = 0
    var endedCount = 0
    let vm = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: { beganCount += 1 },
      onEndBackupImport: { endedCount += 1 }
    )

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let radioID = UUID()
    let expiredMessage = makeDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "old",
      createdAt: now.addingTimeInterval(-10 * 86400)
    )
    let freshMessage = makeDirectMessage(
      radioID: radioID,
      contactID: UUID(),
      text: "new",
      createdAt: now.addingTimeInterval(-3600)
    )
    let envelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 2),
      messages: [expiredMessage, freshMessage]
    )

    vm.presentPreview(envelope, now: now)
    #expect(vm.expiredBackupMessageCount == 1)
    #expect(vm.activeRetentionPeriodForBackupWarning == .sevenDays)
    #expect(vm.keepMessagesForeverOnImport == true)

    vm.performImport()
    try await waitUntil("Import completes") {
      if case .success = vm.importState { true } else { false }
    }

    #expect(beganCount == 1)
    #expect(endedCount == 1)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == MessageRetentionPeriod.forever.rawValue)
  }

  @Test
  func `import failure restores prior retention preference and toggle OFF preserves finite retention`() async throws {
    let suiteName = "AppBackupViewModelTests.retentionRollback.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container)
    let vm = AppBackupViewModel(connectionManager: manager, defaults: defaults)

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let envelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 1),
      messages: [
        makeDirectMessage(
          radioID: UUID(),
          contactID: UUID(),
          text: "old",
          createdAt: now.addingTimeInterval(-10 * 86400)
        ),
      ]
    )

    vm.presentPreview(envelope, now: now)
    await manager.persistenceStore.setBackupImportFaultInjection {
      throw NSError(domain: "Test", code: 1)
    }

    vm.performImport()
    try await waitUntil("Import fails") {
      if case .failed = vm.importState { true } else { false }
    }
    await manager.persistenceStore.setBackupImportFaultInjection(nil)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)

    vm.presentPreview(envelope, now: now)
    vm.keepMessagesForeverOnImport = false
    vm.performImport()
    try await waitUntil("Import succeeds with toggle OFF") {
      if case .success = vm.importState { true } else { false }
    }
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)
  }

  @Test
  func `presentPreview counts expired roomMessages, excludes reaction wires, preserves finite retention when zero expired, and rolls back on cancel`() async throws {
    let suiteName = "AppBackupViewModelTests.retentionCoverage.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)

    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container, defaults: defaults)
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let radioID = UUID()
    let oldDate = now.addingTimeInterval(-10 * 86400)
    let freshDate = now.addingTimeInterval(-3600)

    let expiredDM = makeDirectMessage(radioID: radioID, contactID: UUID(), text: "old", createdAt: oldDate)
    let expiredReactionWire = MessageDTO(
      id: UUID(),
      radioID: radioID,
      contactID: expiredDM.contactID,
      channelIndex: nil,
      text: "+r:abc:👍",
      timestamp: UInt32(oldDate.timeIntervalSince1970),
      createdAt: oldDate,
      direction: .outgoing,
      status: .sent,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: nil,
      isRead: true,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0,
      reactionTargetMessageID: expiredDM.id
    )
    let expiredRoom = RoomMessageDTO(
      id: UUID(),
      sessionID: UUID(),
      authorKeyPrefix: Data([0x01, 0x02, 0x03, 0x04]),
      authorName: "Bob",
      text: "old room",
      timestamp: UInt32(oldDate.timeIntervalSince1970),
      createdAt: oldDate,
      isFromSelf: false,
      status: .delivered,
      failureSeen: false
    )

    let mixedEnvelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 2, roomMessageCount: 1),
      messages: [expiredDM, expiredReactionWire],
      roomMessages: [expiredRoom]
    )

    let vm = AppBackupViewModel(connectionManager: manager, defaults: defaults)
    vm.presentPreview(mixedEnvelope, now: now)
    #expect(vm.expiredBackupMessageCount == 2)

    let freshEnvelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 1),
      messages: [makeDirectMessage(radioID: radioID, contactID: UUID(), text: "new", createdAt: freshDate)]
    )
    vm.presentPreview(freshEnvelope, now: now)
    #expect(vm.expiredBackupMessageCount == 0)
    #expect(vm.keepMessagesForeverOnImport == true)
    vm.performImport(now: now)
    try await waitUntil("Fresh import succeeds") {
      if case .success = vm.importState { true } else { false }
    }
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)

    let cancelGate = BackupTestGate()
    var endCount = 0
    let cancelVM = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: { await cancelGate.wait() },
      onEndBackupImport: { endCount += 1 }
    )
    cancelVM.presentPreview(mixedEnvelope, now: now)
    cancelVM.performImport(now: now)
    try await waitUntil("Cancel VM enters importing") {
      if case .importing = cancelVM.importState { true } else { false }
    }
    cancelVM.cancelImport()
    await cancelGate.open()
    try await waitUntil("Cancel VM finishes cancelled") {
      if case .cancelled = cancelVM.importState { true } else { false }
    }
    #expect(endCount == 1)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)

    var midImportEndCount = 0
    let midImportCancelVM = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: {},
      onEndBackupImport: { midImportEndCount += 1 }
    )
    await manager.persistenceStore.setBackupImportFaultInjection { throw CancellationError() }
    defer {
      Task { await manager.persistenceStore.setBackupImportFaultInjection(nil) }
    }
    midImportCancelVM.presentPreview(mixedEnvelope, now: now)
    midImportCancelVM.performImport(now: now)
    try await waitUntil("Mid-import cancel rolls back retention") {
      if case .cancelled = midImportCancelVM.importState { true } else { false }
    }
    await manager.persistenceStore.setBackupImportFaultInjection(nil)
    #expect(midImportEndCount == 1)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)
  }

  @Test
  func `performImport re-checks connection, snapshots post-await rollback value, and re-prompts when retention shortens`() async throws {
    let suiteName = "AppBackupViewModelTests.postAwait.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let container = try PersistenceStore.createContainer(inMemory: true)
    let manager = ConnectionManager(modelContainer: container, defaults: defaults)
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let oldDate = now.addingTimeInterval(-10 * 86400)
    let envelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 1),
      messages: [makeDirectMessage(radioID: UUID(), contactID: UUID(), text: "old", createdAt: oldDate)]
    )

    defaults.set(MessageRetentionPeriod.forever.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    var shortenedEndCount = 0
    let shortenVM = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: {
        defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
      },
      onEndBackupImport: { shortenedEndCount += 1 }
    )
    shortenVM.presentPreview(envelope, now: now)
    #expect(shortenVM.expiredBackupMessageCount == 0)
    shortenVM.performImport(now: now)
    try await waitUntil("Returns to preview after retention shortened") {
      if case .preview = shortenVM.importState { shortenVM.expiredBackupMessageCount == 1 } else { false }
    }
    #expect(shortenedEndCount == 1)
    #expect(shortenVM.activeRetentionPeriodForBackupWarning == .sevenDays)
    #expect(shortenVM.keepMessagesForeverOnImport == true)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)

    defaults.set(MessageRetentionPeriod.fourteenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    let rollbackVM = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: {
        defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
      }
    )
    let veryOldEnvelope = AppBackupEnvelope(
      appVersion: "1.0",
      appBuild: "1",
      manifest: BackupManifest(messageCount: 1),
      messages: [makeDirectMessage(radioID: UUID(), contactID: UUID(), text: "20d", createdAt: now.addingTimeInterval(-20 * 86400))]
    )
    rollbackVM.presentPreview(veryOldEnvelope, now: now)
    #expect(rollbackVM.expiredBackupMessageCount == 1)
    await manager.persistenceStore.setBackupImportFaultInjection { throw NSError(domain: "Test", code: 2) }
    rollbackVM.performImport(now: now)
    try await waitUntil("Rollback import fails") {
      if case .failed = rollbackVM.importState { true } else { false }
    }
    await manager.persistenceStore.setBackupImportFaultInjection(nil)
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)

    defaults.set(MessageRetentionPeriod.sevenDays.rawValue, forKey: AppStorageKey.messageRetentionDays.rawValue)
    var connectedEndCount = 0
    let connectedVM = AppBackupViewModel(
      connectionManager: manager,
      defaults: defaults,
      onBeginBackupImport: {
        manager.setTestState(connectionState: .ready)
      },
      onEndBackupImport: { connectedEndCount += 1 }
    )
    connectedVM.presentPreview(envelope, now: now)
    connectedVM.performImport(now: now)
    try await waitUntil("Connected import dismisses") {
      if case .idle = connectedVM.importState { connectedEndCount == 1 } else { false }
    }
    #expect(defaults.integer(forKey: AppStorageKey.messageRetentionDays.rawValue) == 7)
  }
}

private actor BackupTestGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    for waiter in pending {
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
