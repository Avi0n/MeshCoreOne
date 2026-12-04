import Foundation

/// Serial drain of `Sendable` envelopes. Only `.requeueAfterPark` respawns; `.halt` and `CancellationError` halt and retain the row.
/// The drain `Task` captures `self` strongly until completion so a popped owner cannot strand an in-flight send.
actor SendQueue<Envelope: Sendable> {
  typealias Sender = @Sendable (Envelope) async throws -> SendDisposition
  typealias OnError = @Sendable (Error, Envelope) async -> Void

  /// Fires once per drain pass after the inner `while !pending.isEmpty`
  /// completes. The parameter is the most recent non-cancellation
  /// `Error` raised by `send(_:)` during this drain (or `nil` if no
  /// envelope failed). Last-error-wins matches the original
  /// `processQueue`'s `var pendingError: String?` semantics.
  typealias OnDrain = @Sendable (Error?) async -> Void

  private var pending: [Envelope] = []
  private var processingTask: Task<Void, Never>?
  private let send: Sender
  private let onError: OnError
  private let onDrain: OnDrain

  init(
    send: @escaping Sender,
    onError: @escaping OnError,
    onDrain: @escaping OnDrain
  ) {
    self.send = send
    self.onError = onError
    self.onDrain = onDrain
  }

  /// Append an envelope and ensure a drain task is running.
  func enqueue(_ envelope: Envelope) {
    pending.append(envelope)
    ensureDraining()
  }

  #if DEBUG
    /// Number of envelopes waiting. Exposed for tests; no view consumer.
    var count: Int {
      pending.count
    }

    var isDrainingForTesting: Bool {
      processingTask != nil
    }

    /// Await the current drain pass to completion. If no drain is in
    /// progress this returns immediately. Used by tests to synchronize
    /// on the drain task without polling — production consumers observe
    /// drain completion via the `onDrain` callback.
    func awaitDrainCompletion() async {
      await processingTask?.value
    }
  #endif

  /// Cancels and joins the drain before its service graph is replaced.
  /// Cancelled sends are requeued without respawning; a later enqueue can restart the drain.
  func cancelDrain() async {
    let worker = processingTask
    worker?.cancel()
    await worker?.value
  }

  private func ensureDraining() {
    // Only one task in flight at a time. A draining task that requeued
    // via CancellationError but hasn't yet completed still holds the
    // slot; taskCompleted will respawn after it returns.
    guard processingTask == nil else { return }
    spawnDrainTask()
  }

  private func spawnDrainTask() {
    processingTask = Task { [self] in
      let shouldRespawn = await drain()
      taskCompleted(shouldRespawn: shouldRespawn)
    }
  }

  private func taskCompleted(shouldRespawn: Bool) {
    processingTask = nil
    if Task.isCancelled { return }
    if shouldRespawn, !pending.isEmpty {
      spawnDrainTask()
    }
  }

  private func drain() async -> Bool {
    var lastError: Error?
    repeat {
      while !pending.isEmpty {
        let envelope = pending.removeFirst()
        do {
          switch try await send(envelope) {
          case .completed:
            break
          case .requeueAfterPark:
            pending.insert(envelope, at: 0)
            return true
          case .halt:
            pending.insert(envelope, at: 0)
            return false
          }
        } catch is CancellationError {
          pending.insert(envelope, at: 0)
          return false
        } catch {
          lastError = error
          await onError(error, envelope)
        }
      }
      // Outer re-check after onDrain handler suspends. The handler
      // typically calls loadMessages/loadConversations, during which an
      // enqueue can land. Without this outer pass, that envelope would
      // sit in pending with no scheduled drain until a future enqueue.
      await onDrain(lastError)
    } while !pending.isEmpty
    return false
  }
}
