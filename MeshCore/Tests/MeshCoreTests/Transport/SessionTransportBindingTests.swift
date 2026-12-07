// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
@testable import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("Session transport binding")
struct SessionTransportBindingTests {
  @Test
  func `revocation rejects every queued physical submission and receive access`() async throws {
    let physical = GatedPhysicalTransport()
    let binding = SessionTransportBinding()
    let transport = SessionBoundTransport(transport: physical, binding: binding)
    let writing = Task { try await transport.send(Data([1])) }
    while await !physical.sendIsWaiting {
      await Task.yield()
    }

    binding.revoke()
    let settled = CallTracker()
    let joining = Task {
      await binding.waitForQuiescence()
      settled.markCalled()
    }
    try await waitUntil("binding join should register or return") {
      binding.quiescenceWaiterCountForTesting > 0 || settled.wasCalled
    }
    #expect(!settled.wasCalled)
    await physical.releaseSend()
    await #expect(throws: CancellationError.self) { try await writing.value }
    await joining.value

    await #expect(throws: CancellationError.self) { try await transport.connect() }
    await #expect(throws: CancellationError.self) { try await transport.sendWithoutResponse(Data([2])) }
    var iterator = await transport.receivedData.makeAsyncIterator()
    #expect(await iterator.next() == nil)
    #expect(await physical.submissions.isEmpty)

    let replacement = SessionBoundTransport(transport: physical, binding: SessionTransportBinding())
    try await replacement.sendWithoutResponse(Data([3]))
    #expect(await physical.submissions == [Data([3])])
  }

  @Test
  func `serializer quiescence waits for exchange after its caller is cancelled`() async throws {
    let serializer = RequestResponseSerializer()
    let gate = ExchangeGate()
    let caller = Task {
      try await serializer.withSerialization { await gate.wait() }
    }
    while await !gate.isWaiting {
      await Task.yield()
    }
    caller.cancel()
    await #expect(throws: CancellationError.self) { try await caller.value }

    let settled = CallTracker()
    let joining = Task {
      await serializer.waitForQuiescence()
      settled.markCalled()
    }
    try await waitUntil("serializer join should register or return") {
      await serializer.quiescenceWaiterCountForTesting > 0 || settled.wasCalled
    }
    #expect(!settled.wasCalled)
    await gate.release()
    await joining.value
    #expect(settled.wasCalled)
    let probe = try await serializer.withSerialization { true }
    #expect(probe)
  }

  @Test
  func `bound send withholds notifyingSubmitted until physical submission and skips on revocation`() async throws {
    let physical = GatedPhysicalTransport()
    let binding = SessionTransportBinding()
    let transport = SessionBoundTransport(transport: physical, binding: binding)
    let submitted = CallTracker()

    let parked = Task {
      try await transport.send(Data([0x10])) {
        submitted.markCalled()
      }
    }
    try await waitUntil("physical send should park") {
      await physical.sendIsWaiting
    }
    #expect(!submitted.wasCalled)

    binding.revoke()
    await physical.releaseSend()
    await #expect(throws: CancellationError.self) { try await parked.value }
    #expect(!submitted.wasCalled)
    #expect(await physical.submissions.isEmpty)

    let activeTransport = SessionBoundTransport(transport: physical, binding: SessionTransportBinding())
    let activeSubmitted = CallTracker()
    let activeSend = Task {
      try await activeTransport.send(Data([0x11])) {
        activeSubmitted.markCalled()
      }
    }
    try await waitUntil("active physical send should park") {
      await physical.sendIsWaiting
    }
    #expect(!activeSubmitted.wasCalled)
    await physical.releaseSend()
    try await activeSend.value
    #expect(activeSubmitted.wasCalled)
    #expect(await physical.submissions == [Data([0x11])])
  }

  @Test
  func `bound MockTransport withholds notifyingSubmitted while parked before submission`() async throws {
    let mock = MockTransport()
    try await mock.connect()
    await mock.holdNextSendBeforeSubmission()
    let transport = SessionBoundTransport(transport: mock, binding: SessionTransportBinding())
    let submitted = CallTracker()

    let task = Task {
      try await transport.send(Data([0x22])) {
        submitted.markCalled()
      }
    }
    try await waitUntil("mock should park before submission") {
      await mock.submissionIsWaiting
    }
    #expect(!submitted.wasCalled)

    await mock.releaseHeldSubmission()
    try await task.value
    #expect(submitted.wasCalled)
    #expect(await mock.sentData == [Data([0x22])])
  }
}

private actor GatedPhysicalTransport: MeshTransport {
  private var waiter: CheckedContinuation<Void, Never>?
  private(set) var submissions: [Data] = []
  var sendIsWaiting: Bool {
    waiter != nil
  }

  var isConnected: Bool {
    true
  }

  var receivedData: AsyncStream<Data> {
    AsyncStream { $0.finish() }
  }

  func connect() {}
  func disconnect() {}
  func send(_ data: Data) {
    submissions.append(data)
  }

  func send(_ data: Data, sessionBinding: SessionTransportBinding) async throws {
    try await send(data, sessionBinding: sessionBinding, notifyingSubmitted: {})
  }

  func send(
    _ data: Data,
    sessionBinding: SessionTransportBinding,
    notifyingSubmitted: @escaping @Sendable () -> Void
  ) async throws {
    await withCheckedContinuation { waiter = $0 }
    try sessionBinding.performIfActive {
      submissions.append(data)
      notifyingSubmitted()
    }
  }

  func releaseSend() {
    waiter?.resume()
    waiter = nil
  }
}

private actor ExchangeGate {
  private var waiter: CheckedContinuation<Void, Never>?
  var isWaiting: Bool {
    waiter != nil
  }

  func wait() async {
    await withCheckedContinuation { waiter = $0 }
  }

  func release() {
    waiter?.resume()
    waiter = nil
  }
}
