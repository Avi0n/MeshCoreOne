// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Provides a simulated transport for testing and local development.
///
/// `MockTransport` allows developers to test MeshCore functionality without requiring
/// physical hardware or Bluetooth availability. It maintains a history of sent data
/// and provides methods to inject simulated responses from the device.
///
/// ## Testing Strategy
///
/// Use `MockTransport` in unit tests to verify that commands are correctly formatted and
/// sent by the session, and that the session correctly handles various device responses.
///
/// ## Example
///
/// ```swift
/// let mock = MockTransport()
/// let session = MeshCoreSession(transport: mock)
/// try await session.start()
///
/// // Simulate a device response
/// await mock.simulateOK()
///
/// // Verify what was sent
/// let sent = await mock.sentData
/// XCTAssertFalse(sent.isEmpty)
/// ```
public actor MockTransport: MeshTransport {
  /// Stores the history of all data packets sent through this transport.
  public var sentData: [Data] = []

  private var dataStream: AsyncStream<Data>
  private var dataContinuation: AsyncStream<Data>.Continuation
  private var receiveStreamNeedsReset = false

  /// An asynchronous stream of raw data injected via simulation.
  public var receivedData: AsyncStream<Data> {
    dataStream
  }

  /// Indicates whether the mock transport is currently "connected".
  public private(set) var isConnected = false

  private var _supportsWriteWithoutResponse = false

  /// Reports the configured Write-Without-Response capability. Defaults to `false` so
  /// existing tests exercise the acknowledged path unless they opt in.
  public var supportsWriteWithoutResponse: Bool {
    _supportsWriteWithoutResponse
  }

  /// Opts this transport into advertising Write-Without-Response, so a session routes
  /// through its pipelined `getChannels` path instead of the serial fallback.
  public func setSupportsWriteWithoutResponse(_ supported: Bool) {
    _supportsWriteWithoutResponse = supported
  }

  /// 1-based index of the first send that should fail, simulating a mid-burst transport drop.
  private var failSendsFromIndex: Int?

  private var shouldRejectNextSendBeforeSubmission = false

  /// Parks the next `send` until `releaseHeldSend()`.
  private var parkNextSend = false
  private var heldSendShouldFail = false
  private var heldSendContinuation: CheckedContinuation<Void, Error>?

  /// Parks the next `send` before the frame is recorded.
  private var parkBeforeSubmission = false
  private var beforeSubmissionContinuation: CheckedContinuation<Void, Error>?

  /// True while a send is parked in `holdNextSend`.
  public private(set) var sendIsWaiting = false

  /// True while a send is parked before the frame is recorded.
  public private(set) var submissionIsWaiting = false

  /// Makes the `index`-th (1-based) and all later sends throw, simulating a disconnect that
  /// strikes after some commands have already gone out.
  public func failSends(fromSendIndex index: Int) {
    failSendsFromIndex = index
  }

  /// The next send throws ``MeshTransportError/notConnected`` and is not recorded.
  public func rejectNextSendBeforeSubmission() {
    shouldRejectNextSendBeforeSubmission = true
  }

  /// Parks the next send so a test can inject a reply or a loss before the write returns.
  public func holdNextSend() {
    parkNextSend = true
  }

  /// Parks the next send before the frame is recorded and before a reply can prove it.
  public func holdNextSendBeforeSubmission() {
    parkBeforeSubmission = true
  }

  /// Resumes a send parked by `holdNextSendBeforeSubmission`. A no-op when nothing is parked.
  public func releaseHeldSubmission() {
    let continuation = beforeSubmissionContinuation
    beforeSubmissionContinuation = nil
    submissionIsWaiting = false
    continuation?.resume()
  }

  /// The parked send throws `MeshTransportError.sendFailed` when released.
  public func failHeldSend() {
    heldSendShouldFail = true
  }

  /// Resumes the parked send. A no-op when nothing is parked.
  public func releaseHeldSend() {
    parkNextSend = false
    let continuation = heldSendContinuation
    heldSendContinuation = nil
    sendIsWaiting = false
    if heldSendShouldFail {
      heldSendShouldFail = false
      continuation?.resume(throwing: MeshTransportError.sendFailed("simulated send failure"))
    } else {
      continuation?.resume()
    }
  }

  /// Initializes a new mock transport in a disconnected state.
  public init() {
    let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
    dataStream = stream
    dataContinuation = continuation
  }

  /// Sets the transport state to connected.
  public func connect() async throws {
    if receiveStreamNeedsReset {
      (dataStream, dataContinuation) = AsyncStream.makeStream(of: Data.self)
      receiveStreamNeedsReset = false
    }
    isConnected = true
  }

  /// Sets the transport state to disconnected and finishes the data stream.
  public func disconnect() async {
    isConnected = false
    dataContinuation.finish()
    receiveStreamNeedsReset = true
  }

  /// Records the sent data and ensures the transport is connected.
  ///
  /// - Parameter data: The raw bytes to be recorded.
  /// - Throws: ``MeshTransportError/notConnected`` if the transport is not connected.
  public func send(_ data: Data) async throws {
    try await send(data, notifyingSubmitted: {})
  }

  public func send(_ data: Data, notifyingSubmitted: @escaping @Sendable () -> Void) async throws {
    try await performSend(data, sessionBinding: nil, notifyingSubmitted: notifyingSubmitted)
  }

  public func send(
    _ data: Data,
    sessionBinding: SessionTransportBinding,
    notifyingSubmitted: @escaping @Sendable () -> Void
  ) async throws {
    try await performSend(data, sessionBinding: sessionBinding, notifyingSubmitted: notifyingSubmitted)
  }

  private func performSend(
    _ data: Data,
    sessionBinding: SessionTransportBinding?,
    notifyingSubmitted: @escaping @Sendable () -> Void
  ) async throws {
    try sessionBinding?.checkActive()
    guard isConnected else {
      throw MeshTransportError.notConnected
    }
    if shouldRejectNextSendBeforeSubmission {
      shouldRejectNextSendBeforeSubmission = false
      throw MeshTransportError.notConnected
    }
    if let threshold = failSendsFromIndex, sentData.count + 1 >= threshold {
      throw MeshTransportError.sendFailed("simulated send failure")
    }
    if parkBeforeSubmission {
      parkBeforeSubmission = false
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        beforeSubmissionContinuation = continuation
        submissionIsWaiting = true
      }
    }
    if let sessionBinding {
      try sessionBinding.performIfActive {
        sentData.append(data)
        notifyingSubmitted()
      }
    } else {
      sentData.append(data)
      notifyingSubmitted()
    }
    if parkNextSend {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        heldSendContinuation = continuation
        sendIsWaiting = true
      }
    }
  }

  /// Injects raw data into the `receivedData` stream to simulate a device response.
  ///
  /// - Parameter data: The raw bytes to be received by the session.
  public func simulateReceive(_ data: Data) {
    dataContinuation.yield(data)
  }

  /// Injects a successful "OK" response into the stream.
  ///
  /// - Parameter value: An optional 32-bit value to include in the OK response (little-endian).
  public func simulateOK(value: UInt32? = nil) {
    var data = Data([ResponseCode.ok.rawValue])
    if let value {
      data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }
    simulateReceive(data)
  }

  /// Injects an error response into the stream.
  ///
  /// - Parameter code: The raw error code byte.
  public func simulateError(code: UInt8) {
    simulateReceive(Data([ResponseCode.error.rawValue, code]))
  }

  /// Empties the `sentData` history.
  public func clearSentData() {
    sentData.removeAll()
  }
}
