import Foundation

public extension RemoteNodeService {
  // MARK: - Link Disconnection

  /// Stops remote work and publishes disconnected sessions, returning their IDs
  /// so only previously connected sessions are re-authenticated after link recovery.
  func handleLinkDisconnection(radioID: UUID) async -> Set<UUID> {
    beginRetirement()
    await stopEventMonitoring()
    let connectedSessions: [RemoteNodeSessionDTO]
    do {
      connectedSessions = try await dataStore.fetchRemoteNodeSessions(radioID: radioID)
        .filter { $0.isConnected && $0.isRoom }
    } catch {
      logger.error("Failed to fetch connected sessions for Link disconnection: \(error)")
      return []
    }

    guard !connectedSessions.isEmpty else { return [] }

    logger.info("Link disconnection: marking \(connectedSessions.count) session(s) disconnected")
    var sessionIDs: Set<UUID> = []

    for session in connectedSessions {
      sessionIDs.insert(session.id)
      stopKeepAlive(sessionID: session.id)
      do {
        try await dataStore.markSessionDisconnected(session.id)
      } catch {
        logger.error("Failed to mark session \(session.id) disconnected: \(error)")
      }
      eventBroadcaster.yield(.sessionStateChanged(sessionID: session.id, isConnected: false))
    }

    return sessionIDs
  }

  // MARK: - Link Reconnection

  /// Re-authenticates the sessions captured before link loss.
  /// An empty set leaves reconnection to the user.
  func handleLinkReconnection(radioID: UUID, sessionIDs: Set<UUID>) async {
    guard !isReauthenticating else {
      logger.info("Skipping re-auth: already in progress")
      return
    }

    guard !sessionIDs.isEmpty, !isRetired else { return }
    isReauthenticating = true
    defer { isReauthenticating = false }

    logger.info("Link reconnection: checking \(sessionIDs.count) session(s)")
    for sessionID in sessionIDs {
      guard !Task.isCancelled, !isRetired else { return }
      guard sessionAuthGenerations[sessionID, default: 0] == 0 else { continue }
      guard let remoteSession = try? await dataStore.fetchRemoteNodeSession(id: sessionID),
            remoteSession.radioID == radioID,
            !remoteSession.isConnected else {
        continue
      }
      guard !Task.isCancelled, !isRetired else { return }
      guard sessionAuthGenerations[sessionID, default: 0] == 0 else { continue }

      let previousPermission = remoteSession.permissionLevel
      do {
        let result = try await loginForReconnection(
          session: remoteSession,
          minimumPermission: previousPermission,
          expectedAuthGeneration: 0
        )
        if result.permissionLevel(for: remoteSession.role) < previousPermission {
          logger.warning("Re-auth downgraded session \(sessionID), keeping disconnected")
        }
      } catch RemoteNodeError.cancelled {
        continue
      } catch is CancellationError {
        guard !Task.isCancelled, !isRetired else { return }
        continue
      } catch {
        guard !Task.isCancelled, !isRetired else { return }
        logger.warning("Re-auth failed for session \(sessionID): \(error)")
      }
    }
  }
}
