import Foundation
import MC1Services

/// Owns the service event-stream subscriptions that feed `MessageEventStream`
/// and the session-state counter on `AppState`. Extracted from
/// `AppState.wireMessageEvents` to keep `AppState` focused on app-level state.
///
/// Holds `AppState` weakly to avoid extending its lifetime; the stream is held
/// strongly because the dispatcher is the sole producer.
///
/// Each subscription is registered synchronously in the wiring method before
/// its consuming task starts, so events emitted during the connection-ready /
/// sync-start window are never dropped. Each consuming task then `for await`s
/// the captured stream. `ServiceContainer.tearDown()` finishes every stream
/// and `cancelAll()` cancels the tasks, so neither a stale container nor a
/// stale subscription can outlive a reconnect.
@MainActor
final class MessageEventDispatcher {
  private weak var appState: AppState?
  private let stream: MessageEventStream

  /// Stream-consuming tasks, cancelled on re-wire and on disconnect.
  /// Each consumed stream also ends when its `ServiceContainer` is torn down.
  private var tasks: [Task<Void, Never>] = []
  private var context: ConnectionCallbackContext?

  init(appState: AppState, stream: MessageEventStream) {
    self.appState = appState
    self.stream = stream
  }

  func wire(snapshot: ConnectionSnapshot) {
    guard let appState, appState.connectionManager.isCurrent(snapshot) else { return }
    cancelAll()
    context = ConnectionCallbackContext(snapshot)
    let services = snapshot.services
    wireSyncCoordinator(services.syncCoordinator)
    wireHeardRepeats(services.heardRepeatsService)
    wireCorescope(services.corescopeService)
    wireRxLogRegionUpdates(services.rxLogService)
    wireRemoteNode(services.remoteNodeService)
    wireRoomServer(services.roomServerService)
    wireMessageService(services.messageService, corescopeService: services.corescopeService)
  }

  /// Cancels every stream-consuming task. Called before re-wiring against a
  /// fresh `ServiceContainer` and from `AppState`'s disconnect teardown.
  func cancelAll() {
    for task in tasks {
      task.cancel()
    }
    tasks.removeAll()
    context = nil
  }

  private func wireSyncCoordinator(_ syncCoordinator: SyncCoordinator) {
    guard let context else { return }
    let events = syncCoordinator.dataEvents()
    let task = Task { [weak appState, stream] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        switch event {
        case let .directMessageReceived(message, contact, scope):
          let store = appState.connectionManager.persistenceStore
          guard await (try? store.currentDirectMessageContact(contact, scope: scope)) != nil,
                scope.isCurrent else { continue }
          guard !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
          stream.send(.directMessageReceived(message: message, contact: contact, scope: scope))
          // Keep a closed conversation's warm coordinator current so a reopen
          // renders the new tail on the first frame (no-op when open or cold).
          appState.ensureChatPrewarmRefresher().noteDirectMessage(contact: contact)
        case let .channelMessageReceived(message, channelIndex, scope):
          guard scope.isCurrent else { continue }
          stream.send(.channelMessageReceived(
            message: message, channelIndex: channelIndex, scope: scope
          ))
          appState.ensureChatPrewarmRefresher().noteChannelMessage(
            radioID: message.radioID,
            channelIndex: channelIndex
          )
        case let .roomMessageReceived(message, roomID, scope):
          guard scope.isCurrent else { continue }
          stream.send(.roomMessageReceived(message: message, sessionID: message.sessionID, roomID: roomID, scope: scope))
        case let .reactionReceived(messageID, summary, scope, contact):
          if let scope, let contact {
            let store = appState.connectionManager.persistenceStore
            guard await (try? store.currentDirectMessageContact(contact, scope: scope)) != nil,
                  scope.isCurrent else { continue }
            guard !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
          }
          stream.send(.reactionReceived(messageID: messageID, summary: summary))
          await appState.handleReactionNotification(messageID: messageID)
        case .contactsChanged, .conversationsChanged:
          break
        }
      }
    }
    tasks.append(task)
  }

  private func wireHeardRepeats(_ heardRepeatsService: HeardRepeatsService) {
    guard let context else { return }
    let events = heardRepeatsService.events()
    let task = Task { [weak appState, stream] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        stream.send(.heardRepeatRecorded(messageID: event.messageID, count: event.count))
      }
    }
    tasks.append(task)
  }

  private func wireCorescope(_ corescopeService: CorescopeService) {
    guard let context else { return }
    let events = corescopeService.events()
    let task = Task { [weak appState, stream] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        stream.send(.corescopeUpdated(messageID: event.messageID))
      }
    }
    tasks.append(task)
  }

  private func wireRxLogRegionUpdates(_ rxLogService: RxLogService) {
    guard let context else { return }
    let events = rxLogService.regionUpdateEvents()
    let task = Task { [weak appState, stream] in
      for await messageIDs in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        guard !messageIDs.isEmpty else { continue }
        stream.send(.messagesRegionUpdated(messageIDs: messageIDs))
      }
    }
    tasks.append(task)
  }

  private func wireRemoteNode(_ remoteNodeService: RemoteNodeService) {
    guard let context else { return }
    let events = remoteNodeService.events()
    let task = Task { [weak appState] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        switch event {
        case .sessionStateChanged:
          appState.handleSessionStateChange()
        }
      }
    }
    tasks.append(task)
  }

  private func wireRoomServer(_ roomServerService: RoomServerService) {
    guard let context else { return }
    let events = roomServerService.events()
    let task = Task { [weak appState, stream] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        switch event {
        case let .statusUpdated(messageID, status):
          if status == .failed {
            stream.send(.roomMessageFailed(messageID: messageID))
          } else {
            stream.send(.roomMessageStatusUpdated(messageID: messageID))
          }
        case .connectionRecovered:
          appState.handleSessionStateChange()
        }
      }
    }
    tasks.append(task)
  }

  private func wireMessageService(_ messageService: MessageService, corescopeService: CorescopeService) {
    guard let context else { return }
    let events = messageService.statusEvents()
    let task = Task { [weak appState, stream] in
      for await event in events {
        guard let appState, !Task.isCancelled, context.isCurrent(appState.connectionManager) else { return }
        switch event {
        case let .statusResolved(messageID, status, roundTripTime):
          if status == .sent { Task { await corescopeService.track(messageID: messageID) } }
          stream.send(.messageStatusResolved(messageID: messageID, status: status, roundTripTime: roundTripTime))
        case let .resent(messageID):
          Task { await corescopeService.track(messageID: messageID) }
          stream.send(.messageResent(messageID: messageID))
        case let .retrying(messageID, attempt, maxAttempts):
          stream.send(.messageRetrying(messageID: messageID, attempt: attempt, maxAttempts: maxAttempts))
        case let .routingChanged(contactID, isFlood):
          stream.send(.routingChanged(contactID: contactID, isFlood: isFlood))
        case let .failed(messageID):
          stream.send(.messageFailed(messageID: messageID))
        case let .reactionAccepted(messageID, summary):
          stream.send(.reactionReceived(messageID: messageID, summary: summary))
        }
      }
    }
    tasks.append(task)
  }
}
