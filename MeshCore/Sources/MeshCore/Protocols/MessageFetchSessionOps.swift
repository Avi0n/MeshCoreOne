// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Session operations for draining the device's message queue.
public protocol MessageFetchSessionOps: Actor {
  /// Returns one message at a time from the device's message queue. Call repeatedly
  /// until ``MessageResult/noMoreMessages`` is returned to drain the queue.
  ///
  /// - Parameter timeout: Optional timeout override in seconds. Uses the session's default timeout when `nil`.
  /// - Returns: A ``MessageResult`` containing the fetched message, if any.
  /// - Throws: `MeshCoreError` if the fetch fails.
  func getMessage(timeout: TimeInterval?) async throws -> MessageResult

  /// Starts automatic message fetching in response to device notifications.
  func startAutoMessageFetching(drainPending: Bool) async

  /// Stops the automatic fetching started by ``startAutoMessageFetching()``.
  func stopAutoMessageFetching()

  /// Blocks new queue reads and lets an already-issued read finish.
  func suspendMessageFetching() async throws

  /// Allows queue reads and drains any backlog when auto-fetch is enabled.
  func resumeMessageFetching()
}

// MARK: - Default Implementations

public extension MessageFetchSessionOps {
  /// Starts automatic message fetching without queueing an initial drain.
  func startAutoMessageFetching() async {
    await startAutoMessageFetching(drainPending: false)
  }

  /// Fetches one message using the session's default timeout.
  func getMessage() async throws -> MessageResult {
    try await getMessage(timeout: nil)
  }
}
