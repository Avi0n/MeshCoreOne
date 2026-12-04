import Foundation
@testable import MC1Services
import Testing

@Suite("SendQueue disposition", .timeLimit(.minutes(1)))
struct SendQueueDispositionTests {
  private actor Recorder {
    var attempts = 0
    var errorCount = 0
    var drainCount = 0

    func recordAttempt() -> Int {
      attempts += 1
      return attempts
    }

    func recordError() {
      errorCount += 1
    }

    func recordDrain() {
      drainCount += 1
    }
  }

  @Test
  func `synthetic CancellationError halts without respawning`() async {
    let recorder = Recorder()
    let queue = SendQueue<Int>(
      send: { _ in
        _ = await recorder.recordAttempt()
        throw CancellationError()
      },
      onError: { _, _ in await recorder.recordError() },
      onDrain: { _ in await recorder.recordDrain() }
    )

    await queue.enqueue(1)
    await queue.awaitDrainCompletion()

    #expect(await recorder.attempts == 1)
    #expect(await recorder.errorCount == 0)
    #expect(await recorder.drainCount == 0)
    #expect(await queue.count == 1)
    #expect(await queue.isDrainingForTesting == false)
  }

  @Test
  func `halt disposition leaves envelope queued without respawning`() async {
    let recorder = Recorder()
    let queue = SendQueue<Int>(
      send: { _ in
        _ = await recorder.recordAttempt()
        return .halt
      },
      onError: { _, _ in await recorder.recordError() },
      onDrain: { _ in await recorder.recordDrain() }
    )

    await queue.enqueue(1)
    await queue.awaitDrainCompletion()

    #expect(await recorder.attempts == 1)
    #expect(await recorder.errorCount == 0)
    #expect(await recorder.drainCount == 0)
    #expect(await queue.count == 1)
    #expect(await queue.isDrainingForTesting == false)
  }

  @Test
  func `requeueAfterPark respawns and completes on retry`() async throws {
    let recorder = Recorder()
    let queue = SendQueue<Int>(
      send: { _ in
        let attempt = await recorder.recordAttempt()
        return attempt == 1 ? .requeueAfterPark : .completed
      },
      onError: { _, _ in await recorder.recordError() },
      onDrain: { _ in await recorder.recordDrain() }
    )

    await queue.enqueue(1)
    try await waitUntil("requeueAfterPark must respawn until completion") {
      let attempts = await recorder.attempts
      let draining = await queue.isDrainingForTesting
      return attempts == 2 && !draining
    }

    #expect(await recorder.errorCount == 0)
    #expect(await recorder.drainCount == 1)
    #expect(await queue.count == 0)
  }
}
