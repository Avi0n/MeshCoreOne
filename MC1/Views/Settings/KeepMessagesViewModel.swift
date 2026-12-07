import Foundation
import MC1Services

@Observable
@MainActor
final class KeepMessagesViewModel {
  enum Phase: Equatable {
    case idle
    case counting(target: MessageRetentionPeriod)
    case confirming(target: MessageRetentionPeriod, expiredCount: Int)
    case pruning(target: MessageRetentionPeriod)
  }

  struct Confirmation: Equatable {
    let target: MessageRetentionPeriod
    let expiredCount: Int
  }

  private(set) var phase: Phase = .idle
  private(set) var isConfirmationPresented = false
  var errorMessage: String?

  @ObservationIgnored private var countExpiredProvider: (@MainActor (Date) async throws -> Int)?
  @ObservationIgnored private var setPeriodHandler: (@MainActor (MessageRetentionPeriod) -> Void)?
  @ObservationIgnored private var applyPeriodHandler: (@MainActor (MessageRetentionPeriod) async throws -> MessageRetentionPruneResult)?
  @ObservationIgnored private var isApplyingProvider: @MainActor () -> Bool = { false }
  @ObservationIgnored private var countTask: Task<Void, Never>?

  var isBusy: Bool {
    phase != .idle || isApplyingProvider()
  }

  var isPruning: Bool {
    if case .pruning = phase { return true }
    return isApplyingProvider()
  }

  var confirmation: Confirmation? {
    guard case let .confirming(target, expiredCount) = phase else { return nil }
    return Confirmation(target: target, expiredCount: expiredCount)
  }

  func configure(
    countExpired: @escaping @MainActor (Date) async throws -> Int,
    setPeriod: @escaping @MainActor (MessageRetentionPeriod) -> Void,
    applyPeriod: @escaping @MainActor (MessageRetentionPeriod) async throws -> MessageRetentionPruneResult,
    isApplyingProvider: @escaping @MainActor () -> Bool
  ) {
    countExpiredProvider = countExpired
    setPeriodHandler = setPeriod
    applyPeriodHandler = applyPeriod
    self.isApplyingProvider = isApplyingProvider
  }

  func select(_ target: MessageRetentionPeriod, current: MessageRetentionPeriod, now: Date = .now) {
    guard !isBusy, target != current else { return }
    errorMessage = nil

    guard target.isShorter(than: current), let cutoff = target.cutoffDate(relativeTo: now) else {
      setPeriodHandler?(target)
      return
    }

    guard let countExpiredProvider else { return }
    phase = .counting(target: target)
    countTask?.cancel()
    countTask = Task { [weak self] in
      guard let self else { return }
      do {
        let count = try await countExpiredProvider(cutoff)
        guard !Task.isCancelled, phase == .counting(target: target) else { return }
        if count == 0 {
          setPeriodHandler?(target)
          phase = .idle
        } else {
          phase = .confirming(target: target, expiredCount: count)
          isConfirmationPresented = true
        }
      } catch is CancellationError {
        if phase == .counting(target: target) {
          phase = .idle
        }
      } catch {
        guard phase == .counting(target: target) else { return }
        phase = .idle
        errorMessage = error.userFacingMessage
      }
    }
  }

  func setConfirmationPresented(_ presented: Bool) {
    isConfirmationPresented = presented
    if !presented, case .confirming = phase {
      phase = .idle
    }
  }

  func cancelConfirmation() {
    isConfirmationPresented = false
    guard case .confirming = phase else { return }
    phase = .idle
  }

  @discardableResult
  func confirmShortening(target: MessageRetentionPeriod) -> Task<Void, Never>? {
    guard !isApplyingProvider(), let applyPeriodHandler else { return nil }
    switch phase {
    case .idle, .confirming:
      break
    case .counting, .pruning:
      return nil
    }
    isConfirmationPresented = false
    phase = .pruning(target: target)
    errorMessage = nil
    return Task { [weak self] in
      do {
        _ = try await applyPeriodHandler(target)
        self?.phase = .idle
      } catch is CancellationError {
        self?.phase = .idle
      } catch {
        self?.phase = .idle
        self?.errorMessage = error.userFacingMessage
      }
    }
  }

  func handleDisappear() {
    countTask?.cancel()
    countTask = nil
    isConfirmationPresented = false
    switch phase {
    case .counting, .confirming:
      phase = .idle
    case .idle, .pruning:
      break
    }
  }
}
