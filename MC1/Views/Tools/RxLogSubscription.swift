import Foundation
import MC1Services

/// Subscribe/unsubscribe lifecycle for an `RxLogService` entry stream, shared by the
/// RX Log and Live Map view models. Each owner keeps its own pause, grouping, and selection.
@MainActor
final class RxLogSubscription {
  private var streamTask: Task<Void, Never>?
  /// Bumped by every subscribe and unsubscribe so a load that resumes after
  /// hide cannot install a stream for a subscription that already ended.
  private var generation: UInt = 0

  /// The provider reads live state, so change detection needs the instance
  /// seen at the previous subscribe. Weak, so a torn-down container's
  /// deallocated service reads as a change.
  private weak var subscribedService: RxLogService?

  /// Loads existing rows, then installs the live stream. The task is stored before
  /// `load` returns, so an `unsubscribe` during that load cannot install a stream afterward.
  /// `onServiceChange` runs first, synchronously, when the service differs from the last subscribe.
  func subscribe(
    to service: RxLogService,
    onServiceChange: () -> Void,
    load: @escaping @MainActor (RxLogService) async -> [RxLogEntryDTO],
    onLoaded: @escaping @MainActor ([RxLogEntryDTO]) -> Void,
    onEntry: @escaping @MainActor (RxLogEntryDTO) -> Void
  ) async {
    unsubscribe()

    if subscribedService !== service {
      onServiceChange()
    }
    subscribedService = service

    let expectedGeneration = generation
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      var resumed = false
      let resumeOnce = {
        guard !resumed else { return }
        resumed = true
        continuation.resume()
      }
      let task = Task { @MainActor [weak self] in
        guard self != nil else {
          resumeOnce()
          return
        }
        let loaded = await load(service)
        guard !Task.isCancelled, expectedGeneration == self?.generation else {
          resumeOnce()
          return
        }
        onLoaded(loaded)
        let stream = service.entryStream()
        resumeOnce()
        for await entry in stream {
          guard !Task.isCancelled, expectedGeneration == self?.generation else { break }
          onEntry(entry)
        }
      }
      streamTask = task
    }
  }

  func unsubscribe() {
    generation &+= 1
    streamTask?.cancel()
    streamTask = nil
  }

  #if DEBUG
    var streamTaskForTesting: Task<Void, Never>? {
      streamTask
    }
  #endif
}
