// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

#if canImport(Network)
  import Foundation
  import Network
  import os

  /// Errors that can occur during WiFi transport operations.
  public enum WiFiTransportError: Error, Sendable, Equatable {
    case connectionFailed(String)
    case connectionTimeout
    case notConnected
    case sendFailed(String)
    case sendTimeout
    case invalidHost
    case invalidPort
    case notConfigured
  }

  /// TCP transport for connecting to MeshCore devices over WiFi.
  ///
  /// Configure connection info before calling `connect()`:
  /// ```swift
  /// let transport = WiFiTransport()
  /// await transport.setConnectionInfo(host: "192.168.1.50", port: 5000)
  /// try await transport.connect()
  /// ```
  public actor WiFiTransport: MeshTransport {
    private let logger = Logger(subsystem: "MeshCore", category: "WiFiTransport")

    private let nwQueue = DispatchQueue(label: "com.meshcore.wifi-transport", qos: .userInitiated)
    private var connection: NWConnection?
    private var frameDecoder = WiFiFrameDecoder()

    // AsyncStream created in init so receivedData is valid before connect()
    private let dataStream: AsyncStream<Data>
    private let dataContinuation: AsyncStream<Data>.Continuation

    private var _isConnected = false
    private var isEstablishing = false
    private var pendingConnectFailure: Error?

    // Connection configuration (set before connect())
    private var configuredHost: String?
    private var configuredPort: UInt16?

    /// Thread-safe continuation state (protects against multiple resumes)
    private var connectContinuation: CheckedContinuation<Void, Error>?

    /// Disconnection notification
    private var disconnectionHandler: (@Sendable (Error?, CFAbsoluteTime) -> Void)?

    // MARK: - Configuration

    /// Connection timeout duration
    public static let connectionTimeout: Duration = .seconds(10)

    /// Write timeout duration
    public static let writeTimeout: Duration = .seconds(5)

    // MARK: - MeshTransport Protocol

    public var receivedData: AsyncStream<Data> {
      dataStream
    }

    public var isConnected: Bool {
      _isConnected
    }

    /// TCP streams pipeline natively: back-to-back sends queue in the socket buffer and the radio
    /// drains them at its loop cadence, so windowed channel reads avoid the per-round-trip stall
    /// that serial reads pay over WiFi. There is no ATT write characteristic, so
    /// `supportsWriteWithoutResponse` stays false and `sendWithoutResponse` routes to `send`.
    public var supportsPipelinedReads: Bool {
      true
    }

    public init() {
      // Create stream in init so receivedData is valid before connect()
      let (stream, continuation) = AsyncStream<Data>.makeStream()
      dataStream = stream
      dataContinuation = continuation
    }

    /// Configures the connection target. Must be called before `connect()`.
    public func setConnectionInfo(host: String, port: UInt16) {
      configuredHost = host
      configuredPort = port
    }

    /// Sets a handler to be called when the connection is unexpectedly lost.
    public func setDisconnectionHandler(_ handler: @escaping @Sendable (Error?, CFAbsoluteTime) -> Void) {
      disconnectionHandler = handler
    }

    /// Clears the disconnection handler (call before user-initiated disconnect)
    public func clearDisconnectionHandler() {
      disconnectionHandler = nil
    }

    /// Returns the configured connection info, if set.
    public var connectionInfo: (host: String, port: UInt16)? {
      guard let host = configuredHost, let port = configuredPort else { return nil }
      return (host, port)
    }

    /// Establishes a TCP connection to the configured host and port.
    /// Call `setConnectionInfo(host:port:)` first.
    public func connect() async throws {
      try await performConnect(sessionBinding: nil)
    }

    public func connect(sessionBinding: SessionTransportBinding) async throws {
      try await performConnect(sessionBinding: sessionBinding)
    }

    private func performConnect(sessionBinding: SessionTransportBinding?) async throws {
      try sessionBinding?.checkActive()
      // Idempotent: skip if already connected. Without this guard,
      // session.start() orphans the TCP connection the caller already established.
      if _isConnected {
        logger.info("Already connected, skipping redundant connect()")
        return
      }

      guard let host = configuredHost, let port = configuredPort else {
        throw WiFiTransportError.notConfigured
      }

      logger.info("Connecting to \(host):\(port)")

      let hostEndpoint = NWEndpoint.Host(host)
      guard let portEndpoint = NWEndpoint.Port(rawValue: port) else {
        throw WiFiTransportError.invalidPort
      }

      let endpoint = NWEndpoint.hostPort(host: hostEndpoint, port: portEndpoint)

      // Disable Nagle's algorithm. The companion protocol is small-frame request-response
      // (each getChannel is one command and one reply), and Nagle interacting with the peer's
      // delayed-ACK injects a fixed per-round-trip stall that serial channel reads pay once per
      // channel. Streamed traffic such as contacts coalesces and hides it; ping-pong reads do not.
      let tcpOptions = NWProtocolTCP.Options()
      tcpOptions.noDelay = true
      let parameters = NWParameters(tls: nil, tcp: tcpOptions)

      let newConnection = NWConnection(to: endpoint, using: parameters)
      connection = newConnection
      isEstablishing = true
      pendingConnectFailure = nil

      // Race connection against timeout
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          try await self.performConnection(newConnection, sessionBinding: sessionBinding)
        }

        group.addTask {
          try await Task.sleep(for: Self.connectionTimeout)
          throw WiFiTransportError.connectionTimeout
        }

        // Wait for first task to complete or throw
        do {
          try await group.next()
          group.cancelAll()
        } catch {
          group.cancelAll()
          self.isEstablishing = false
          self.pendingConnectFailure = nil
          // Resume the parked connection continuation on every failure path,
          // including caller-task cancellation; the group cannot finish
          // tearing down while that child stays suspended.
          self.cancelPendingConnection(throwing: error)
          throw error
        }
      }

      isEstablishing = false
      if let failure = pendingConnectFailure {
        pendingConnectFailure = nil
        throw failure
      }
      guard connection === newConnection else {
        throw WiFiTransportError.notConnected
      }
      _isConnected = true
      startReceiving(for: newConnection)
    }

    /// Performs the actual connection wait via continuation.
    private func performConnection(_ newConnection: NWConnection, sessionBinding: SessionTransportBinding?) async throws {
      try Task.checkCancellation()
      guard connection === newConnection else {
        throw WiFiTransportError.connectionFailed("Connection cancelled")
      }

      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        self.connectContinuation = continuation

        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
          guard let newConnection else { return }
          Task { [weak self] in
            await self?.handleStateChange(state, from: newConnection)
          }
        }

        do {
          if let sessionBinding {
            try sessionBinding.performIfActive {
              newConnection.start(queue: nwQueue)
            }
          } else {
            newConnection.start(queue: nwQueue)
          }
        } catch {
          connectContinuation = nil
          continuation.resume(throwing: error)
        }
      }
    }

    /// Cancels a pending connection attempt, resuming the parked
    /// continuation with the error that caused the failure.
    private func cancelPendingConnection(throwing error: Error) {
      connection?.stateUpdateHandler = nil
      connection?.cancel()
      connection = nil
      _isConnected = false

      if let continuation = connectContinuation {
        connectContinuation = nil
        continuation.resume(throwing: error)
      }
    }

    public func disconnect() async {
      logger.info("Disconnecting")
      disconnectionHandler = nil // Clear before cancel to prevent a spurious callback
      connection?.stateUpdateHandler = nil
      connection?.cancel()
      connection = nil
      _isConnected = false
      isEstablishing = false
      pendingConnectFailure = nil
      frameDecoder.reset()
      dataContinuation.finish()

      // Clear any pending continuation
      if let continuation = connectContinuation {
        continuation.resume(throwing: WiFiTransportError.connectionFailed("Disconnected"))
        connectContinuation = nil
      }
    }

    private struct SendState: Sendable {
      var continuation: CheckedContinuation<Void, Error>?
      var isCancelled = false
    }

    public func send(_ data: Data) async throws {
      try await performSend(data, sessionBinding: nil, notifyingSubmitted: nil)
    }

    public func send(_ data: Data, notifyingSubmitted: @escaping @Sendable () -> Void) async throws {
      try await performSend(data, sessionBinding: nil, notifyingSubmitted: notifyingSubmitted)
    }

    public func send(_ data: Data, sessionBinding: SessionTransportBinding) async throws {
      try await performSend(data, sessionBinding: sessionBinding, notifyingSubmitted: nil)
    }

    public func send(
      _ data: Data,
      sessionBinding: SessionTransportBinding,
      notifyingSubmitted: @escaping @Sendable () -> Void
    ) async throws {
      try await performSend(data, sessionBinding: sessionBinding, notifyingSubmitted: notifyingSubmitted)
    }

    public func sendWithoutResponse(_ data: Data, sessionBinding: SessionTransportBinding) async throws {
      try await performSend(data, sessionBinding: sessionBinding, notifyingSubmitted: nil)
    }

    private func performSend(
      _ data: Data,
      sessionBinding: SessionTransportBinding?,
      notifyingSubmitted: (@Sendable () -> Void)?
    ) async throws {
      try sessionBinding?.checkActive()
      guard let connection, _isConnected else {
        throw WiFiTransportError.notConnected
      }

      let frame = WiFiFrameCodec.encode(data)

      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          // Lock-protected state prevents double-resume and races between
          // onCancel and physical socket submission.
          let state = OSAllocatedUnfairLock(initialState: SendState())

          try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
              let alreadyCancelled = state.withLock { stored -> Bool in
                if Task.isCancelled || stored.isCancelled {
                  stored.isCancelled = true
                  return true
                }
                stored.continuation = continuation
                return false
              }
              if alreadyCancelled {
                continuation.resume(throwing: CancellationError())
                return
              }

              let submit: () throws -> Void = {
                let canSubmit = state.withLock { !$0.isCancelled }
                guard canSubmit else {
                  throw CancellationError()
                }
                notifyingSubmitted?()
                connection.send(content: frame, completion: .contentProcessed { error in
                  sessionBinding?.endOperation()
                  if let cont = state.withLock({ let cont = $0.continuation; $0.continuation = nil; return cont }) {
                    if let error {
                      cont.resume(throwing: WiFiTransportError.sendFailed(error.localizedDescription))
                    } else {
                      cont.resume()
                    }
                  }
                })
              }
              do {
                if let sessionBinding {
                  try sessionBinding.beginOperation()
                  do {
                    try sessionBinding.performIfActive(submit)
                  } catch {
                    sessionBinding.endOperation()
                    throw error
                  }
                } else {
                  try submit()
                }
              } catch {
                let waiting = state.withLock { stored -> CheckedContinuation<Void, Error>? in
                  let waiting = stored.continuation
                  stored.continuation = nil
                  return waiting
                }
                waiting?.resume(throwing: error)
              }
            }
          } onCancel: {
            if let cont = state.withLock({
              $0.isCancelled = true
              let cont = $0.continuation
              $0.continuation = nil
              return cont
            }) {
              cont.resume(throwing: CancellationError())
            }
          }
        }

        group.addTask {
          try await Task.sleep(for: Self.writeTimeout)
          throw WiFiTransportError.sendTimeout
        }

        try await group.next()
        group.cancelAll()
      }
    }

    // MARK: - Private

    private func handleStateChange(_ state: NWConnection.State, from source: NWConnection) {
      guard connection === source else { return }
      applyStateChange(state)
    }

    func applyStateChange(_ state: NWConnection.State) {
      guard connection != nil else { return }

      switch state {
      case .ready:
        logger.info("Connection ready")
        if let continuation = connectContinuation {
          connectContinuation = nil
          continuation.resume()
        }

      case let .failed(error):
        logger.error("Connection failed: \(error.localizedDescription)")
        handleFailureState(
          connectError: WiFiTransportError.connectionFailed(error.localizedDescription),
          terminationError: error
        )

      case .cancelled:
        logger.info("Connection cancelled")
        handleFailureState(
          connectError: WiFiTransportError.connectionFailed("Connection cancelled"),
          terminationError: nil
        )

      case let .waiting(error):
        logger.warning("Connection waiting: \(error.localizedDescription)")
        handleFailureState(
          connectError: WiFiTransportError.connectionFailed(error.localizedDescription),
          terminationError: error
        )

      default:
        break
      }
    }

    private func handleFailureState(connectError: Error, terminationError: Error?) {
      if isEstablishing {
        pendingConnectFailure = connectError
        cancelPendingConnection(throwing: connectError)
      } else {
        handleReceiveTermination(terminationError)
      }
    }

    private func startReceiving(for source: NWConnection) {
      guard connection === source, _isConnected else { return }

      source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak source] content, _, isComplete, error in
        guard let source else { return }
        Task { [weak self] in
          await self?.handleReceiveCompletion(
            content: content,
            isComplete: isComplete,
            error: error,
            from: source
          )
        }
      }
    }

    private func handleReceiveCompletion(
      content: Data?,
      isComplete: Bool,
      error: NWError?,
      from source: NWConnection
    ) {
      guard connection === source else { return }

      if let data = content {
        processReceivedData(data)
      }

      if let error {
        logger.error("Receive error: \(error.localizedDescription)")
        handleReceiveTermination(error)
        return
      }

      if isComplete {
        logger.info("Connection closed by peer")
        handleReceiveTermination(nil)
        return
      }

      guard _isConnected else { return }
      startReceiving(for: source)
    }

    /// Finishes the stream on connection loss. The connected guard makes state and
    /// receive callbacks share one teardown and one disconnection notification.
    private func handleReceiveTermination(_ error: Error?) {
      guard _isConnected else { return }
      _isConnected = false
      connection?.stateUpdateHandler = nil
      connection?.cancel()
      connection = nil
      frameDecoder.reset()
      dataContinuation.finish()
      disconnectionHandler?(error, CFAbsoluteTimeGetCurrent())
    }

    private func processReceivedData(_ data: Data) {
      let frames = frameDecoder.decode(data)
      for frame in frames {
        dataContinuation.yield(frame)
      }
    }
  }
#endif
