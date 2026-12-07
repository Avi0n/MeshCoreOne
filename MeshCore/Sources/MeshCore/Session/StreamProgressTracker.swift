// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Tracks progress of a streamed read (the contact notification stream or the windowed
/// channel-read pipeline) so a watchdog can distinguish "still streaming" from "idle" by
/// comparing the generation across an inactivity gap.
actor StreamProgressTracker {
  struct Snapshot {
    let generation: Int
    let elapsed: TimeInterval
  }

  private var generation = 0
  private let startedAt = Date()

  func markProgress() {
    generation += 1
  }

  func snapshot() -> Snapshot {
    Snapshot(
      generation: generation,
      elapsed: Date().timeIntervalSince(startedAt)
    )
  }
}
