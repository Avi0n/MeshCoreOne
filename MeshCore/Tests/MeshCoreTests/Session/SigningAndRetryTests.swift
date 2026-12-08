// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation
@testable import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("Signing and retry workflows", .timeLimit(.minutes(1)))
struct SigningAndRetryTests {
  private static let commandTimeout: TimeInterval = 10
  private static let acknowledgementTimeout: TimeInterval = 4

  @Test(arguments: [1, 2])
  func `retry observes an acknowledgement received before send completes`(attempts: Int) async throws {
    let (session, transport, clock) = try await startedSession()
    let observed = await session.events(filter: .anyAcknowledgement)
    let ackObserved = Task { await observed.first { _ in true } }
    await transport.holdNextSend()
    let sending = Task {
      try await session.sendMessageWithRetry(
        to: Data(repeating: 2, count: 32), text: "Message", maxAttempts: attempts,
        timeout: Self.acknowledgementTimeout
      )
    }
    try await waitUntil { await transport.sendIsWaiting }
    await transport.simulateReceive(Data([0x06, 0, 1, 2, 3, 4, 50, 0, 0, 0]))
    await transport.simulateReceive(Data([0x82, attempts == 1 ? 1 : 9, 2, 3, 4, 50, 0, 0, 0]))
    #expect(await ackObserved.value != nil)
    await transport.releaseHeldSend()
    if attempts == 2 {
      // The first acknowledgement does not match, so the attempt stays parked until its deadline.
      try await waitUntil("unmatched acknowledgement should park the attempt") {
        clock.sleeperCount == 1 && clock.nextSleepDuration == .seconds(Self.acknowledgementTimeout)
      }
      clock.advance(by: .seconds(Self.acknowledgementTimeout))
      try await waitUntil { await transport.sentData.count == 2 }
      await transport.simulateReceive(Data([0x82, 1, 2, 3, 4, 50, 0, 0, 0]))
      await transport.simulateReceive(Data([0x06, 0, 5, 6, 7, 8, 50, 0, 0, 0]))
      await transport.simulateReceive(Data([0x82, 5, 6, 7, 8, 50, 0, 0, 0]))
    }
    let result = try await sending.value
    #expect(result?.expectedAck == (attempts == 1 ? Data([1, 2, 3, 4]) : Data([5, 6, 7, 8])))
    #expect(await transport.sentData.count == attempts)
    await session.stop()
  }

  @Test(arguments: [true, false])
  func `cancelling retry releases its acknowledgement subscription`(duringSend: Bool) async throws {
    let (session, transport, _) = try await startedSession()
    if duringSend { await transport.holdNextSend() }
    let sending = Task {
      try await session.sendMessageWithRetry(
        to: Data(repeating: 2, count: 32), text: "Message", maxAttempts: 1, timeout: Self.acknowledgementTimeout
      )
    }
    try await waitUntil { await transport.sentData.count == 1 }
    if duringSend {
      try await waitUntil { await transport.sendIsWaiting }
    } else {
      await transport.simulateReceive(Data([0x06, 0, 1, 2, 3, 4, 50, 0, 0, 0]))
      try await waitUntil { await session.dispatcher.subscriberCountForTest == 1 }
    }
    sending.cancel()
    await #expect(throws: CancellationError.self) { _ = try await sending.value }
    if duringSend {
      await transport.simulateReceive(Data([0x06, 0, 1, 2, 3, 4, 50, 0, 0, 0]))
      await transport.releaseHeldSend()
    }
    try await waitUntil { await session.dispatcher.subscriberCountForTest == 0 }
    #expect(await transport.sentData.count == 1)
    await session.stop()
  }

  @Test(arguments: [false, true])
  func `concurrent signing workflows each sign their own input`(cancelFirst: Bool) async throws {
    let (session, transport, _) = try await startedSession()
    let firstData = Data("AAAA".utf8)
    let secondData = Data("BBBB".utf8)
    let first = Task { try await session.sign(firstData, chunkSize: 2, timeout: Self.commandTimeout) }
    try await waitUntil { await transport.sentData.count == 1 }
    let second = Task { try await session.sign(secondData, chunkSize: 2, timeout: Self.commandTimeout) }
    await Task.yield()
    if cancelFirst { first.cancel() }

    let key = Curve25519.Signing.PrivateKey()
    var buffer: Data?
    var signedInputs: [Data] = []
    for index in 0..<8 {
      try await waitUntil { await transport.sentData.count > index }
      let frame = await transport.sentData[index]
      switch frame.first {
      case CommandCode.signStart.rawValue:
        buffer = Data()
        await session.dispatchForTesting(.signStart(maxLength: 8192))
      case CommandCode.signData.rawValue:
        buffer?.append(contentsOf: frame.dropFirst())
        await transport.simulateOK()
      case CommandCode.signFinish.rawValue:
        if let input = buffer {
          signedInputs.append(input)
          buffer = nil
          try await session.dispatchForTesting(.signature(key.signature(for: input)))
        } else {
          await transport.simulateError(code: ErrorCode.badState.rawValue)
        }
      default:
        Issue.record("Unexpected signing command")
      }
    }
    #expect(signedInputs == [firstData, secondData])
    if cancelFirst {
      await #expect(throws: CancellationError.self) { _ = try await first.value }
    } else if let signature = try? await first.value {
      #expect(key.publicKey.isValidSignature(signature, for: firstData))
    } else {
      Issue.record("First signing workflow failed")
    }
    if let signature = try? await second.value {
      #expect(key.publicKey.isValidSignature(signature, for: secondData))
    } else {
      Issue.record("Second signing workflow failed")
    }
    await session.stop()
  }

  @Test
  func `signStart and signFinish fail fast on device error`() async throws {
    let (session, transport, _) = try await startedSession()

    let startTask = Task { try await session.signStart() }
    try await waitUntil { await transport.sentData.count == 1 }
    await transport.simulateError(code: 11)
    let startError = await #expect(throws: MeshCoreError.self) { try await startTask.value }
    if case let .deviceError(code)? = startError {
      #expect(code == 11)
    } else {
      Issue.record("Expected deviceError, got \(String(describing: startError))")
    }

    let finishTask = Task { try await session.signFinish() }
    try await waitUntil { await transport.sentData.count == 2 }
    await transport.simulateError(code: 12)
    let finishError = await #expect(throws: MeshCoreError.self) { try await finishTask.value }
    if case let .deviceError(code)? = finishError {
      #expect(code == 12)
    } else {
      Issue.record("Expected deviceError, got \(String(describing: finishError))")
    }

    await session.stop()
  }

  @Test(arguments: [true, false])
  func `sign workflow fails fast on device error at start and finish`(failAtStart: Bool) async throws {
    let (session, transport, _) = try await startedSession()
    let signTask = Task { try await session.sign(Data("AA".utf8), chunkSize: 16, timeout: Self.commandTimeout) }

    try await waitUntil { await transport.sentData.count == 1 }
    if failAtStart {
      await transport.simulateError(code: 21)
    } else {
      await session.dispatchForTesting(.signStart(maxLength: 1024))
      try await waitUntil { await transport.sentData.count == 2 }
      await transport.simulateOK()
      try await waitUntil { await transport.sentData.count == 3 }
      await transport.simulateError(code: 22)
    }

    let error = await #expect(throws: MeshCoreError.self) { try await signTask.value }
    if case let .deviceError(code)? = error {
      #expect(code == (failAtStart ? 21 : 22))
    } else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
    }
    await session.stop()
  }

  private func startedSession() async throws -> (MeshCoreSession, MockTransport, TestClock) {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: Self.commandTimeout),
      clock: clock
    )
    let start = Task { try await session.start() }
    try await waitUntil { await transport.sentData.count == 1 }
    var selfInfo = Data([ResponseCode.selfInfo.rawValue, 1, 22, 22])
    selfInfo.append(Data(repeating: 1, count: 32))
    selfInfo.append(Data(repeating: 0, count: 12))
    selfInfo.append(contentsOf: [0x38, 0xF6, 0x0D, 0, 0x48, 0xE8, 1, 0, 7, 5])
    await transport.simulateReceive(selfInfo)
    try await start.value
    try #require(clock.sleeperCount == 0)
    await transport.clearSentData()
    return (session, transport, clock)
  }
}
