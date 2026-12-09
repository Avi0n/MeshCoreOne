import MC1Services
import OSLog
import SwiftUI

/// ViewModel for room conversation operations
@Observable
@MainActor
final class RoomConversationViewModel {
  private let logger = Logger(subsystem: "com.mc1", category: "RoomConversationViewModel")

  // MARK: - Properties

  /// Current room session
  var session: RemoteNodeSessionDTO?

  /// Room messages
  var messages: [RoomMessageDTO] = []

  /// Materialized tiled rows. Chrome including Translation offer lives here
  /// so `ChatTiledView` reconfigures when a phase changes.
  var tiledRows: [RoomTiledRow] = []

  /// Pending Translation session request. Observed so the view can invalidate
  /// `TranslationSession.Configuration`.
  var translationSessionRequest: TranslationSessionRequest?

  var preferredLanguageCode: String = EnvInputs.defaultPreferredLanguageCode
  var translationOffersEnabled = AppStorageKey.defaultTranslationOffersEnabled

  /// Monotonic generation for in-flight translation. Apply a result only
  /// when it still matches `translationSessionRequest.generation`.
  @ObservationIgnored var translationGeneration: UInt64 = 0

  /// Detected language keyed by message id. Missing key = not yet run;
  /// `.undetermined` = ran, no code.
  var detectedLanguages: [UUID: DetectedLanguage] = [:]
  /// Per-message Translation offer phase. Missing lets
  /// `MessageTranslationChrome.resolved` decide from detection.
  var translationPhases: [UUID: MessageTranslationChrome.Phase] = [:]
  /// Last successful translation per message, keyed by collapsed target
  /// language code. A DE→EN result must not be reused as DE→FR.
  var translationCache: [UUID: [String: String]] = [:]

  /// Loading state
  var isLoading = false

  /// Whether data has been loaded at least once (prevents empty state flash)
  var hasLoadedOnce = false

  /// Whether the most recent message fetch failed (separate from post-fetch bookkeeping errors).
  private(set) var lastLoadFailed = false

  struct FormattingStyle: Equatable {
    let themeID: String
    let isDark: Bool
    let isHighContrast: Bool
    let outgoingTextColor: Color
    let hashtagColor: Color
    let identityGamut: IdentityGamut
    let identityBackgroundLuminances: [Double]

    @MainActor
    init(theme: Theme, colorScheme: ColorScheme, contrast: ColorSchemeContrast) {
      themeID = theme.id
      isDark = colorScheme == .dark
      isHighContrast = contrast == .increased
      outgoingTextColor = theme.outgoingTextColor
      hashtagColor = theme.hashtagColor
      identityGamut = theme.identityGamut
      identityBackgroundLuminances = theme.avatarSurfaceLuminances(
        colorScheme: colorScheme,
        contrast: contrast
      )
    }

    static func == (lhs: FormattingStyle, rhs: FormattingStyle) -> Bool {
      lhs.themeID == rhs.themeID
        && lhs.isDark == rhs.isDark
        && lhs.isHighContrast == rhs.isHighContrast
    }
  }

  /// In-flight message load task so concurrent callers coalesce instead of overlapping fetches.
  @ObservationIgnored private var activeLoadTask: Task<Void, Never>?
  @ObservationIgnored private var activeLoadSessionID: UUID?
  @ObservationIgnored private var activeLoadGeneration: UInt64 = 0
  @ObservationIgnored private var pendingReloadSession: RemoteNodeSessionDTO?
  @ObservationIgnored private var meshSeqCache: [UUID: (text: String, parsed: ParsedMeshSeqMessage?)] = [:]
  @ObservationIgnored private var formattingStyle: FormattingStyle?
  @ObservationIgnored private var formattedProseCache: [UUID: (prose: String, isFromSelf: Bool, attributed: AttributedString)] = [:]

  func applyFormattingStyle(_ style: FormattingStyle) {
    guard formattingStyle != style else { return }
    formattingStyle = style
    formattedProseCache.removeAll()
    refreshTiledRows()
  }

  func cachedParsedMeshSeqByID() -> [UUID: ParsedMeshSeqMessage] {
    var result: [UUID: ParsedMeshSeqMessage] = [:]
    let liveIDs = Set(messages.map(\.id))
    if meshSeqCache.count > liveIDs.count {
      meshSeqCache = meshSeqCache.filter { liveIDs.contains($0.key) }
    }
    if formattedProseCache.count > liveIDs.count {
      formattedProseCache = formattedProseCache.filter { liveIDs.contains($0.key) }
    }
    for message in messages {
      if let cached = meshSeqCache[message.id], cached.text == message.text {
        if let parsed = cached.parsed {
          result[message.id] = parsed
        }
      } else if message.text.contains(MeshSeqCodec.textPrefix) {
        let parsed = MeshSeqCodec.parsedSequenceMessage(from: message.text)
        meshSeqCache[message.id] = (text: message.text, parsed: parsed)
        if let parsed {
          result[message.id] = parsed
        }
      } else {
        meshSeqCache[message.id] = (text: message.text, parsed: nil)
      }
    }
    return result
  }

  func cachedFormattedProse(for message: RoomMessageDTO, proseText: String, isPureSequence: Bool) -> AttributedString? {
    guard !isPureSequence, !proseText.isEmpty, let style = formattingStyle else { return nil }
    if let cached = formattedProseCache[message.id],
       cached.prose == proseText,
       cached.isFromSelf == message.isFromSelf {
      return cached.attributed
    }
    let attributed = MessageText.buildFormattedText(
      text: proseText,
      isOutgoing: message.isFromSelf,
      currentUserName: nil,
      isHighContrast: style.isHighContrast,
      outgoingTextColor: style.outgoingTextColor,
      hashtagColor: style.hashtagColor,
      identityGamut: style.identityGamut,
      identityBackgroundLuminances: style.identityBackgroundLuminances,
      stripMeshSeqTokens: false
    ).text
    formattedProseCache[message.id] = (prose: proseText, isFromSelf: message.isFromSelf, attributed: attributed)
    return attributed
  }

  #if DEBUG
    var testBeforeFetchHook: (@MainActor () async throws -> Void)?
    var testAfterFetchBookkeepingHook: (@MainActor () async throws -> Void)?
  #endif

  /// Error message if any
  var errorMessage: String?

  /// Message text being composed
  var composingText = ""

  /// Whether a message is being sent
  var isSending = false
  private(set) var isRefreshing = false

  // MARK: - Dependencies

  private var roomServerServiceProvider: @MainActor () -> RoomServerService? = { nil }
  var roomServerService: RoomServerService? {
    roomServerServiceProvider()
  }

  private var dataStoreProvider: @MainActor () -> DataStore? = { nil }
  var dataStore: DataStore? {
    dataStoreProvider()
  }

  private var syncCoordinatorProvider: @MainActor () -> SyncCoordinator? = { nil }
  var syncCoordinator: SyncCoordinator? {
    syncCoordinatorProvider()
  }

  private var notificationServiceProvider: @MainActor () -> NotificationService? = { nil }
  var notificationService: NotificationService? {
    notificationServiceProvider()
  }

  /// Pending coalesced reload spawned by `handleEvent`. Non-nil while a reload
  /// is scheduled but not yet fired, so a burst of room events triggers a
  /// single `loadMessages` instead of one per event.
  private var reloadTask: Task<Void, Never>?

  /// Debounce window before a coalesced reload fires. Long enough to batch
  /// the typical LoRa-paced room event burst, short enough that user-visible
  /// state still feels fresh.
  private static let reloadDebounce: Duration = .milliseconds(50)

  /// View-owned drop animation. Weak so a disappeared room cannot start a
  /// flight after its overlay is gone.
  @ObservationIgnored weak var incomingAvatarFlight: IncomingAvatarFlight?

  // MARK: - Initialization

  init() {}

  /// Nil services mirror a disconnected state; operations then no-op.
  func configure(
    roomServerService: @escaping @MainActor () -> RoomServerService?,
    dataStore: @escaping @MainActor () -> DataStore?,
    syncCoordinator: @escaping @MainActor () -> SyncCoordinator?,
    notificationService: @escaping @MainActor () -> NotificationService?
  ) {
    roomServerServiceProvider = roomServerService
    dataStoreProvider = dataStore
    syncCoordinatorProvider = syncCoordinator
    notificationServiceProvider = notificationService
  }

  // MARK: - Messages

  /// Joins an already in-flight load for `session.id` without queueing a
  /// trailing reload, or starts an initial/retry load if needed.
  func ensureMessagesLoaded(for session: RemoteNodeSessionDTO) async {
    if let existingTask = activeLoadTask, activeLoadSessionID == session.id {
      await existingTask.value
      return
    }
    guard !hasLoadedOnce || lastLoadFailed else { return }
    await loadMessages(for: session)
  }

  /// Load messages for the current session
  func loadMessages(for session: RemoteNodeSessionDTO) async {
    if let existingTask = activeLoadTask, activeLoadSessionID == session.id {
      pendingReloadSession = session
      await existingTask.value
      return
    }

    activeLoadTask?.cancel()
    activeLoadGeneration &+= 1
    let generation = activeLoadGeneration
    pendingReloadSession = nil
    activeLoadSessionID = session.id
    isLoading = true

    let task: Task<Void, Never> = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if activeLoadGeneration == generation {
          isLoading = false
          activeLoadTask = nil
          activeLoadSessionID = nil
          pendingReloadSession = nil
        }
      }

      var currentSession = session
      while activeLoadGeneration == generation {
        await performLoadMessages(for: currentSession, generation: generation)
        guard activeLoadGeneration == generation,
              let nextSession = pendingReloadSession,
              nextSession.id == currentSession.id else {
          break
        }
        pendingReloadSession = nil
        currentSession = nextSession
      }
    }
    activeLoadTask = task
    await task.value
  }

  private func performLoadMessages(for session: RemoteNodeSessionDTO, generation: UInt64) async {
    let notificationService = notificationService
    let syncCoordinator = syncCoordinator

    self.session = session
    errorMessage = nil

    let fetched: [RoomMessageDTO]
    do {
      #if DEBUG
        try await testBeforeFetchHook?()
      #endif
      if let roomServerService {
        fetched = try await roomServerService.fetchMessages(sessionID: session.id)
      } else if let dataStore {
        fetched = try await dataStore.fetchRoomMessages(sessionID: session.id, limit: nil, offset: nil)
      } else {
        guard activeLoadGeneration == generation else { return }
        hasLoadedOnce = true
        lastLoadFailed = false
        return
      }
    } catch {
      guard activeLoadGeneration == generation else { return }
      hasLoadedOnce = true
      lastLoadFailed = true
      errorMessage = error.userFacingMessage
      return
    }

    guard activeLoadGeneration == generation else { return }
    messages = fetched
    lastLoadFailed = false
    hasLoadedOnce = true
    refreshTiledRows()

    do {
      #if DEBUG
        try await testAfterFetchBookkeepingHook?()
      #endif
      if let roomServerService {
        try await roomServerService.markAsRead(sessionID: session.id)
        try await dataStore?.markFailedSendsSeen(roomSessionID: session.id)
        await notificationService?.removeDeliveredNotifications(forRoomSessionID: session.id)
        notificationService?.scheduleBadgeUpdate()
        syncCoordinator?.notifyConversationsChanged()
      }
    } catch {
      guard activeLoadGeneration == generation else { return }
      errorMessage = error.userFacingMessage
    }
  }

  /// Insert in server-timestamp order, deduped by id, so the view and
  /// `shouldShowTimestamp` stay chronological before the debounced reload
  /// re-sorts. Live arrivals can be older than the tail (routine on LoRa and
  /// during history sync); ties keep arrival order to match the store's
  /// `[timestamp, createdAt]` sort.
  func appendMessageIfNew(_ message: RoomMessageDTO) {
    guard !messages.contains(where: { $0.id == message.id }) else { return }
    let previousTail = messages.last
    let index = messages.firstIndex { $0.timestamp > message.timestamp } ?? messages.endIndex
    let isTailAppend = index == messages.endIndex
    messages.insert(message, at: index)
    refreshTiledRows()
    if isTailAppend,
       let previous = previousTail,
       Self.incomingClusterContinues(from: previous, to: message) {
      incomingAvatarFlight?.beginFlight(
        from: previous.id,
        to: message.id,
        identity: .initials(name: message.authorDisplayName)
      )
    }
  }

  /// Send a message to the current room
  func sendMessage(text: String) async {
    guard let session,
          let roomServerService,
          !text.isEmpty else {
      composingText = text
      return
    }

    isSending = true
    errorMessage = nil

    do {
      let message = try await roomServerService.postMessage(sessionID: session.id, text: text)
      appendMessageIfNew(message)
    } catch {
      errorMessage = error.userFacingMessage
    }

    isSending = false
  }

  func refreshMessages(for room: RemoteNodeSessionDTO) async {
    guard !isRefreshing, let roomServerService else { return }
    isRefreshing = true
    errorMessage = nil
    defer { isRefreshing = false }

    do {
      try await roomServerService.refreshMessages(for: room)
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.userFacingMessage
    }
  }

  /// Refresh session state from database
  func refreshSession() async {
    guard let session, let dataStore else { return }

    if let updated = try? await dataStore.fetchRemoteNodeSession(id: session.id) {
      self.session = updated
    }
  }

  /// Fold a `MessageEvent` from `MessageEventStream` into view-model state.
  /// Called on the main actor from a SwiftUI `.task` consumer in
  /// `RoomConversationView`. The exhaustive switch is deliberate — a new
  /// `MessageEvent` case becomes a compile error rather than a silent skip.
  func handleEvent(_ event: MessageEvent) async {
    guard let session else { return }

    switch event {
    case let .roomMessageReceived(message, sessionID, roomID, scope):
      // Optimistic append first so the message list sees the new count
      // immediately for unread tracking, then coalesce the reload so a
      // burst of incoming room messages triggers one DB sync, not N.
      guard sessionID == session.id,
            roomID == nil || roomID == session.textRulesID,
            scope.isCurrent else { return }
      appendMessageIfNew(message)
      scheduleCoalescedReload()

    case let .roomMessageStatusUpdated(messageID):
      if messages.contains(where: { $0.id == messageID }) {
        scheduleCoalescedReload()
      }

    case let .roomMessageFailed(messageID):
      if messages.contains(where: { $0.id == messageID }) {
        scheduleCoalescedReload()
        do {
          try await dataStore?.markFailedSendsSeen(roomSessionID: session.id)
          syncCoordinator?.notifyConversationsChanged()
        } catch {
          logger.warning("Failed to mark in-thread room failed send seen: \(error.localizedDescription)")
        }
      }

    case .directMessageReceived, .channelMessageReceived,
         .messageStatusResolved, .messageResent, .messageFailed, .messageRetrying,
         .heardRepeatRecorded, .reactionReceived, .messagesRegionUpdated, .routingChanged:
      // Non-Room events are not Room-scoped. Enumerated explicitly so
      // adding a new MessageEvent case surfaces as a non-exhaustive
      // switch compile error rather than a silent skip.
      break
    }
  }

  /// Schedules a debounced reload so bursts of room events trigger one
  /// `loadMessages` instead of one per event. No-ops if a reload is
  /// already pending.
  private func scheduleCoalescedReload() {
    guard reloadTask == nil else { return }
    reloadTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.reloadDebounce)
      guard let self else { return }
      reloadTask = nil
      guard let session else { return }
      await loadMessages(for: session)
    }
  }

  /// Retry sending a failed room message
  func retryMessage(id: UUID) async {
    guard let roomServerService else { return }

    do {
      let updatedMessage = try await roomServerService.retryMessage(id: id)
      // Update local array
      if let index = messages.firstIndex(where: { $0.id == id }) {
        messages[index] = updatedMessage
        refreshTiledRows()
      }
    } catch {
      errorMessage = error.userFacingMessage
    }
  }

  // MARK: - Timestamp Helpers

  /// Time gap (in seconds) that breaks message grouping for timestamps.
  static let messageGroupingGapSeconds = 300

  /// Determines if a timestamp should be shown for a message at the given index.
  /// Shows timestamp for first message or when there's a gap > 5 minutes.
  static func shouldShowTimestamp(at index: Int, in messages: [RoomMessageDTO]) -> Bool {
    guard index > 0 else { return true }

    let currentMessage = messages[index]
    let previousMessage = messages[index - 1]

    let gap = abs(Int(currentMessage.timestamp) - Int(previousMessage.timestamp))
    return gap > messageGroupingGapSeconds
  }

  /// Incoming rooms cluster on `authorKeyPrefix` plus `messageGroupingGapSeconds`.
  /// Display-name matches do not merge prefixes.
  static func incomingClusterContinues(from earlier: RoomMessageDTO, to later: RoomMessageDTO) -> Bool {
    guard !earlier.isFromSelf, !later.isFromSelf else { return false }
    let gap = abs(Int(later.timestamp) - Int(earlier.timestamp))
    guard gap <= messageGroupingGapSeconds else { return false }
    return earlier.authorKeyPrefix == later.authorKeyPrefix
  }

  /// Name on cluster-start, avatar on cluster-end.
  static func incomingBookends(in messages: [RoomMessageDTO]) -> (nameIDs: Set<UUID>, avatarIDs: Set<UUID>) {
    var nameIDs: Set<UUID> = []
    var avatarIDs: Set<UUID> = []
    for (index, message) in messages.enumerated() {
      guard !message.isFromSelf else { continue }
      let previous = index > 0 ? messages[index - 1] : nil
      let next = index + 1 < messages.count ? messages[index + 1] : nil
      let continuesFromPrevious = previous.map { incomingClusterContinues(from: $0, to: message) } ?? false
      let continuesToNext = next.map { incomingClusterContinues(from: message, to: $0) } ?? false
      if !continuesFromPrevious { nameIDs.insert(message.id) }
      if !continuesToNext { avatarIDs.insert(message.id) }
    }
    return (nameIDs, avatarIDs)
  }

  func buildTiledRows(
    parseByID: [UUID: ParsedMeshSeqMessage],
    translations: [UUID: MessageTranslationChrome] = [:]
  ) -> [RoomTiledRow] {
    let bookends = Self.incomingBookends(in: messages)
    return messages.enumerated().map { index, message in
      let parsed = parseByID[message.id]
      let proseText = parsed?.proseText
      let effectiveProse = proseText ?? message.text
      let formattedProse = cachedFormattedProse(
        for: message,
        proseText: effectiveProse,
        isPureSequence: parsed?.isPureSequenceMessage ?? false
      )
      return RoomTiledRow(
        message: message,
        showTimestamp: Self.shouldShowTimestamp(at: index, in: messages),
        showSenderName: bookends.nameIDs.contains(message.id),
        showAvatar: bookends.avatarIDs.contains(message.id),
        translation: translations[message.id],
        meshSeqs: parsed?.contents ?? [],
        proseText: proseText,
        formattedProse: formattedProse
      )
    }
  }

  static func tiledRows(
    in messages: [RoomMessageDTO],
    translations: [UUID: MessageTranslationChrome] = [:],
    parseByID: [UUID: ParsedMeshSeqMessage]? = nil
  ) -> [RoomTiledRow] {
    let bookends = incomingBookends(in: messages)
    return messages.enumerated().map { index, message in
      let parsed = parseByID != nil
        ? parseByID?[message.id]
        : MeshSeqCodec.parsedSequenceMessage(from: message.text)
      return RoomTiledRow(
        message: message,
        showTimestamp: shouldShowTimestamp(at: index, in: messages),
        showSenderName: bookends.nameIDs.contains(message.id),
        showAvatar: bookends.avatarIDs.contains(message.id),
        translation: translations[message.id],
        meshSeqs: parsed?.contents ?? [],
        proseText: parsed?.proseText
      )
    }
  }
}
