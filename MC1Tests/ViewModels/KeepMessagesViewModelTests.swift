import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("KeepMessagesViewModel")
@MainActor
struct KeepMessagesViewModelTests {
  private enum TestError: LocalizedError {
    case pruneFailed

    var errorDescription: String? {
      "Prune failed"
    }
  }

  @Test
  func `lengthening applies immediately without confirmation`() {
    let vm = KeepMessagesViewModel()
    var appliedImmediate: [MessageRetentionPeriod] = []
    var countCalled = false

    vm.configure(
      countExpired: { _ in
        countCalled = true
        return 0
      },
      setPeriod: { appliedImmediate.append($0) },
      applyPeriod: { _ in .empty },
      isApplyingProvider: { false }
    )

    vm.select(.thirtyDays, current: .sevenDays)

    #expect(countCalled == false)
    #expect(appliedImmediate == [.thirtyDays])
    #expect(vm.phase == .idle)
    #expect(vm.confirmation == nil)
  }

  @Test
  func `shortening with zero expired messages commits silently without alert`() async throws {
    let vm = KeepMessagesViewModel()
    var committed: [MessageRetentionPeriod] = []
    var appliedDestructive = false

    vm.configure(
      countExpired: { _ in 0 },
      setPeriod: { committed.append($0) },
      applyPeriod: { _ in
        appliedDestructive = true
        return .empty
      },
      isApplyingProvider: { false }
    )

    vm.select(.sevenDays, current: .forever)
    try await waitUntil("count completes") { vm.phase == .idle && !committed.isEmpty }

    #expect(committed == [.sevenDays])
    #expect(appliedDestructive == false)
    #expect(vm.confirmation == nil)
  }

  @Test
  func `shortening with expired messages shows confirmation, supports cancel, and commits on delete`() async throws {
    let vm = KeepMessagesViewModel()
    var committedImmediate: [MessageRetentionPeriod] = []
    var appliedTarget: MessageRetentionPeriod?

    vm.configure(
      countExpired: { _ in 42 },
      setPeriod: { committedImmediate.append($0) },
      applyPeriod: { period in
        appliedTarget = period
        return MessageRetentionPruneResult(
          deletedMessages: 42,
          deletedRoomMessages: 0,
          deletedMessageIDs: [],
          affectedConversationIDs: [],
          affectedRoomSessionIDs: []
        )
      },
      isApplyingProvider: { false }
    )

    vm.select(.sevenDays, current: .forever)
    try await waitUntil("enters confirming") { vm.confirmation != nil }

    #expect(vm.isConfirmationPresented == true)
    #expect(vm.confirmation == KeepMessagesViewModel.Confirmation(target: .sevenDays, expiredCount: 42))
    #expect(committedImmediate.isEmpty)

    vm.cancelConfirmation()
    #expect(vm.isConfirmationPresented == false)
    #expect(vm.phase == .idle)
    #expect(vm.confirmation == nil)
    #expect(appliedTarget == nil)

    vm.select(.oneDay, current: .forever)
    try await waitUntil("enters confirming again") { vm.confirmation?.target == .oneDay }
    let presentedConfirmation = try #require(vm.confirmation)
    // Simulate SwiftUI writing isPresented = false before invoking the Delete action.
    vm.setConfirmationPresented(false)
    #expect(vm.isConfirmationPresented == false)
    #expect(vm.phase == .idle)
    #expect(vm.isBusy == false)

    let confirmTask = try #require(vm.confirmShortening(target: presentedConfirmation.target))
    #expect(vm.phase == .pruning(target: .oneDay))
    await confirmTask.value

    #expect(appliedTarget == .oneDay)
    #expect(vm.phase == .idle)
    #expect(vm.errorMessage == nil)

    // Verify action-before-dismissal ordering preserves .pruning and clears presented flag.
    appliedTarget = nil
    vm.select(.sevenDays, current: .forever)
    try await waitUntil("enters confirming third time") { vm.confirmation?.target == .sevenDays }
    let secondConfirmation = try #require(vm.confirmation)
    let secondConfirmTask = try #require(vm.confirmShortening(target: secondConfirmation.target))
    #expect(vm.phase == .pruning(target: .sevenDays))
    vm.setConfirmationPresented(false)
    #expect(vm.phase == .pruning(target: .sevenDays))
    await secondConfirmTask.value
    #expect(appliedTarget == .sevenDays)
    #expect(vm.phase == .idle)

    // Unactioned dismissal leaves the screen unblocked so a new selection starts immediately.
    vm.select(.thirtyDays, current: .forever)
    try await waitUntil("enters confirming for unactioned dismiss") { vm.confirmation?.target == .thirtyDays }
    vm.setConfirmationPresented(false)
    #expect(vm.phase == .idle)
    #expect(vm.isBusy == false)
    vm.select(.oneDay, current: .forever)
    try await waitUntil("can select again after unactioned dismiss") { vm.confirmation?.target == .oneDay }
    vm.cancelConfirmation()
    #expect(vm.phase == .idle)
  }

  @Test
  func `apply failure surfaces errorMessage and resets phase`() async throws {
    let vm = KeepMessagesViewModel()

    vm.configure(
      countExpired: { _ in 10 },
      setPeriod: { _ in },
      applyPeriod: { _ in throw TestError.pruneFailed },
      isApplyingProvider: { false }
    )

    vm.select(.oneDay, current: .forever)
    try await waitUntil("enters confirming") { vm.confirmation != nil }
    let target = try #require(vm.confirmation?.target)
    let confirmTask = try #require(vm.confirmShortening(target: target))
    await confirmTask.value

    #expect(vm.phase == .idle)
    #expect(vm.errorMessage == "Prune failed")
  }

  @Test
  func `isBusy reflects AppState in-flight apply after view re-creation`() {
    let vm = KeepMessagesViewModel()
    var appApplying = true

    vm.configure(
      countExpired: { _ in 0 },
      setPeriod: { _ in },
      applyPeriod: { _ in .empty },
      isApplyingProvider: { appApplying }
    )

    #expect(vm.isBusy == true)
    #expect(vm.isPruning == true)

    appApplying = false
    #expect(vm.isBusy == false)
    #expect(vm.isPruning == false)
  }

  @Test
  func `handleDisappear cancels counting and confirming while preserving pruning`() async throws {
    let vm = KeepMessagesViewModel()
    let countGate = KeepMessagesTestGate()
    let applyGate = KeepMessagesTestGate()
    var committed: [MessageRetentionPeriod] = []

    vm.configure(
      countExpired: { _ in
        await countGate.wait()
        return 5
      },
      setPeriod: { committed.append($0) },
      applyPeriod: { _ in
        await applyGate.wait()
        return .empty
      },
      isApplyingProvider: { false }
    )

    vm.select(.sevenDays, current: .forever)
    #expect(vm.phase == .counting(target: .sevenDays))
    vm.handleDisappear()
    #expect(vm.phase == .idle)
    await countGate.open()
    await Task.yield()
    #expect(vm.phase == .idle)
    #expect(vm.confirmation == nil)
    #expect(committed.isEmpty)

    vm.select(.sevenDays, current: .forever)
    try await waitUntil("enters confirming") { vm.confirmation != nil }
    #expect(vm.isConfirmationPresented == true)
    vm.handleDisappear()
    #expect(vm.phase == .idle)
    #expect(vm.isConfirmationPresented == false)

    vm.select(.oneDay, current: .forever)
    try await waitUntil("enters confirming for prune") { vm.confirmation != nil }
    let target = try #require(vm.confirmation?.target)
    let pruneTask = try #require(vm.confirmShortening(target: target))
    #expect(vm.phase == .pruning(target: .oneDay))
    vm.handleDisappear()
    #expect(vm.phase == .pruning(target: .oneDay))
    await applyGate.open()
    await pruneTask.value
    #expect(vm.phase == .idle)
  }

  @Test
  func `countExpired error resets phase and select ignores same period or busy state`() async throws {
    let vm = KeepMessagesViewModel()
    var appApplying = false
    var setCalls = 0
    var countCalls = 0

    vm.configure(
      countExpired: { _ in
        countCalls += 1
        throw TestError.pruneFailed
      },
      setPeriod: { _ in setCalls += 1 },
      applyPeriod: { _ in .empty },
      isApplyingProvider: { appApplying }
    )

    vm.select(.sevenDays, current: .sevenDays)
    #expect(setCalls == 0)
    #expect(countCalls == 0)

    appApplying = true
    vm.select(.thirtyDays, current: .sevenDays)
    #expect(setCalls == 0)
    #expect(countCalls == 0)

    appApplying = false
    vm.select(.oneDay, current: .forever)
    try await waitUntil("count error surfaces") { vm.phase == .idle && vm.errorMessage != nil }
    #expect(vm.errorMessage == "Prune failed")
    #expect(vm.isBusy == false)
  }
}

private actor KeepMessagesTestGate {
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
