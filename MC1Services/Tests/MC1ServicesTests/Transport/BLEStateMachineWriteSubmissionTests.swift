@preconcurrency import CoreBluetooth
import Foundation
@testable import MC1Services
import MeshCore
import os
import Testing

@Suite("BLE write submission")
struct BLEStateMachineWriteSubmissionTests {
  @Test
  func `a disconnected slot throws before writeValue and a dropped link resumes the pending write`() async throws {
    let harness = BLETransportHarness()
    let machine = BLEStateMachine(centralManager: harness.central)
    _ = try await harness.connect(machine)
    defer { Task { await machine.shutdown() } }

    harness.peripheralState = .disconnected
    await #expect(throws: MeshTransportError.notConnected) {
      try await machine.send(Data([0x01]))
    }
    #expect(harness.writePayloads.isEmpty)

    harness.peripheralState = .connected
    let pending = Task {
      try await machine.send(Data([0x02]))
    }
    let wrote = await harness.awaitCondition { harness.writePayloads == [Data([0x02])] }
    try #require(wrote)
    await machine.disconnect()

    let error = await #expect(throws: BLEError.self) {
      try await pending.value
    }
    guard case .notConnected? = error else {
      Issue.record("Expected the pending write to resume notConnected, got \(String(describing: error))")
      return
    }
  }

  @Test
  func `notifyingSubmitted waits for pacing and write queue and skips if revoked before writeValue`() async throws {
    let harness = BLETransportHarness()
    let clock = BLETestOperationClock()
    let pacing: TimeInterval = 1
    let machine = BLEStateMachine(
      writePacingDelay: pacing,
      centralManager: harness.central,
      operationClock: clock.clock
    )
    _ = try await harness.connect(machine)

    let binding = SessionTransportBinding()
    await machine.setSessionBinding(binding)
    let bleTransport = iOSBLETransport(stateMachine: machine)
    let boundTransport = await bleTransport.makeSessionTransport(deviceID: harness.deviceID, binding: binding)

    let first = Task { try await machine.send(Data([0x01])) }
    try #require(await harness.awaitCondition { harness.writePayloads == [Data([0x01])] })

    let queuedNotified = OSAllocatedUnfairLock(initialState: false)
    let queued = Task {
      try await boundTransport.send(Data([0x02])) {
        queuedNotified.withLock { $0 = true }
      }
    }
    try #require(await harness.awaitCondition { await machine.queuedWriteCount == 1 })
    #expect(!queuedNotified.withLock { $0 })

    await harness.acknowledge(machine)
    try await first.value

    try #require(await harness.awaitCondition { clock.sleeperCount == 1 })
    #expect(!queuedNotified.withLock { $0 })

    clock.advance(by: .seconds(pacing))
    try #require(await harness.awaitCondition { harness.writePayloads == [Data([0x01]), Data([0x02])] })
    #expect(queuedNotified.withLock { $0 })

    await harness.acknowledge(machine)
    try await queued.value

    let pacingNotified = OSAllocatedUnfairLock(initialState: false)
    let revokedDuringPacing = Task {
      try await boundTransport.send(Data([0x03])) {
        pacingNotified.withLock { $0 = true }
      }
    }
    try #require(await harness.awaitCondition { clock.sleeperCount == 1 })
    #expect(!pacingNotified.withLock { $0 })

    binding.revoke()
    clock.advance(by: .seconds(pacing))
    await #expect(throws: CancellationError.self) {
      try await revokedDuringPacing.value
    }
    #expect(!pacingNotified.withLock { $0 })
    #expect(harness.writePayloads == [Data([0x01]), Data([0x02])])
    await machine.shutdown()
  }
}
