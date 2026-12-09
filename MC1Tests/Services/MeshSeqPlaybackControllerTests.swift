import AVFoundation
import Foundation
@testable import MC1
import MC1Services
import Testing

@Suite("MeshSeqPlaybackController Tests")
@MainActor
struct MeshSeqPlaybackControllerTests {
  private static let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
  private static let zeroDuration = "sq1:" + Base91.encode(Data([0x44, 0x50, 0x80]))

  private actor MockAudioBackend: MeshSeqAudioBackend {
    var startCount = 0
    var stopPlaybackCount = 0
    var stopCount = 0
    var scheduledChunks: [[Float]] = []
    var shouldThrowOnStart = false
    var playbackSampleOverride: Int64?
    var holdStopAndDeactivate = false
    private var holdEntryWaiter: CheckedContinuation<Void, Never>?
    private var holdReleaseWaiter: CheckedContinuation<Void, Never>?

    func setShouldThrowOnStart(_ flag: Bool) {
      shouldThrowOnStart = flag
    }

    func setPlaybackSampleOverride(_ value: Int64?) {
      playbackSampleOverride = value
    }

    func setHoldStopAndDeactivate(_ enabled: Bool) {
      holdStopAndDeactivate = enabled
    }

    func waitForStopAndDeactivateEntry() async {
      if holdReleaseWaiter != nil { return }
      await withCheckedContinuation { cont in
        holdEntryWaiter = cont
      }
    }

    func releaseStopAndDeactivate() {
      holdStopAndDeactivate = false
      holdReleaseWaiter?.resume()
      holdReleaseWaiter = nil
    }

    func start(sampleRate: Double) async throws {
      startCount += 1
      if shouldThrowOnStart {
        throw NSError(domain: "MeshSeqTestAudio", code: -1)
      }
    }

    func scheduleChunk(_ samples: [Float]) async throws {
      scheduledChunks.append(samples)
    }

    func stopPlayback() async {
      stopPlaybackCount += 1
    }

    func stopAndDeactivate() async {
      stopCount += 1
      if holdStopAndDeactivate {
        await withCheckedContinuation { cont in
          holdReleaseWaiter = cont
          holdEntryWaiter?.resume()
          holdEntryWaiter = nil
        }
      }
    }

    func currentPlaybackSampleTime() async -> Int64? {
      playbackSampleOverride
    }
  }

  private func waitUntil(
    timeout: Duration = .seconds(3),
    condition: () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
  }

  @Test
  func `play switches targets cleanly and stop deactivates backend`() async {
    let backend = MockAudioBackend()
    let controller = MeshSeqPlaybackController(backend: backend, notificationCenter: NotificationCenter())
    let scope = MeshSeqPlaybackScope.chat(.channel(radioID: UUID(), channelIndex: 0))
    let targetA = MeshSeqPlaybackTarget.message(id: UUID(), scope: scope)
    let targetB = MeshSeqPlaybackTarget.message(id: UUID(), scope: scope)

    controller.play(target: targetA, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { await backend.scheduledChunks.count >= 1 })
    #expect(controller.activeTarget == targetA)
    #expect(controller.isPlaying == true)
    #expect(controller.durationSeconds > 0)

    controller.play(target: targetB, canonicalText: Self.ringtone, loop: true)
    #expect(controller.activeTarget == targetB)
    #expect(controller.isLooping == true)

    controller.stop()
    #expect(controller.activeTarget == nil)
    #expect(controller.isPlaying == false)
    #expect(await waitUntil { await backend.stopCount >= 1 })
  }

  @Test
  func `seek preserves offset in currentPlaybackTime and toggleLoop restarts with updated loop flag`() async {
    let backend = MockAudioBackend()
    let controller = MeshSeqPlaybackController(backend: backend, notificationCenter: NotificationCenter())
    let target = MeshSeqPlaybackTarget.draft(scope: .room(UUID()))

    controller.play(target: target, canonicalText: Self.ringtone, loop: false, initialFraction: 0.5)
    #expect(await waitUntil { await backend.startCount >= 1 && controller.durationSeconds > 0 })
    #expect(controller.currentPlaybackTime() >= controller.durationSeconds * 0.45)

    controller.seek(to: 0.75, for: target)
    #expect(await waitUntil { await backend.startCount >= 2 })
    #expect(controller.currentPlaybackTime() >= controller.durationSeconds * 0.7)

    controller.toggleLoop(target: target, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(controller.isLooping == true)
    #expect(await waitUntil { await backend.startCount >= 3 })

    controller.stop()
    #expect(await waitUntil { !controller.isPlaying && controller.activeTarget == nil })

    let startsAfterStop = await backend.startCount
    controller.toggleLoop(target: target, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(controller.isPlaying == false)
    #expect(controller.activeTarget == nil)
    #expect(controller.resolvedLoop(for: target, defaultLoop: false) == false)
    #expect(await backend.startCount == startsAfterStop)

    controller.toggleLoop(target: target, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(controller.isPlaying == false)
    #expect(controller.resolvedLoop(for: target, defaultLoop: false) == true)
    #expect(await backend.startCount == startsAfterStop)

    controller.togglePlay(target: target, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(controller.isPlaying == true)
    #expect(controller.isLooping == true)
    #expect(await waitUntil { await backend.startCount == startsAfterStop + 1 })

    controller.stop()
  }

  @Test
  func `audio session interruption route change and engine config change stop playback`() async {
    let backend = MockAudioBackend()
    let center = NotificationCenter()
    let controller = MeshSeqPlaybackController(backend: backend, notificationCenter: center)
    let target = MeshSeqPlaybackTarget.draft(scope: .room(UUID()))

    controller.play(target: target, canonicalText: Self.ringtone, loop: true)
    #expect(await waitUntil { controller.activeTarget == target && controller.isPlaying })
    center.post(
      name: AVAudioSession.routeChangeNotification,
      object: nil,
      userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
    )
    #expect(await waitUntil { !controller.isPlaying && controller.activeTarget == nil })

    controller.play(target: target, canonicalText: Self.ringtone, loop: true)
    #expect(await waitUntil { controller.isPlaying })
    center.post(
      name: AVAudioSession.interruptionNotification,
      object: nil,
      userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
    )
    #expect(await waitUntil { !controller.isPlaying })

    controller.play(target: target, canonicalText: Self.ringtone, loop: true)
    #expect(await waitUntil { controller.isPlaying })
    center.post(name: .AVAudioEngineConfigurationChange, object: nil)
    #expect(await waitUntil { !controller.isPlaying })
  }

  @Test
  func `scoped stop zero duration no-op loop cap and backend error surface cleanly`() async {
    let backend = MockAudioBackend()
    let controller = MeshSeqPlaybackController(
      backend: backend,
      notificationCenter: NotificationCenter(),
      maxLoopDurationSeconds: 1.0
    )
    let scopeA = MeshSeqPlaybackScope.room(UUID())
    let scopeB = MeshSeqPlaybackScope.room(UUID())
    let msgID = UUID()
    let targetA = MeshSeqPlaybackTarget.message(id: msgID, scope: scopeA)

    // Zero-duration sequence is a safe no-op
    controller.play(target: targetA, canonicalText: Self.zeroDuration, loop: false)
    #expect(await waitUntil { !controller.isPlaying && controller.activeTarget == nil })
    #expect(await backend.startCount == 0)

    // Scoped stop only affects matching scope
    controller.play(target: targetA, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { await backend.startCount == 1 })
    controller.stop(ifScopeMatches: scopeB)
    #expect(controller.isPlaying == true)
    controller.stop(ifMessageMatches: msgID)
    #expect(controller.isPlaying == false)

    // Loop cap auto-stops cleanly once scheduled samples play past cap
    await backend.setPlaybackSampleOverride(88200)
    controller.play(target: targetA, canonicalText: Self.ringtone, loop: true)
    #expect(await waitUntil(timeout: .seconds(3)) { !controller.isPlaying })

    // Backend start failure surfaces localized error
    await backend.setShouldThrowOnStart(true)
    controller.play(target: targetA, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { controller.errorMessage != nil && !controller.isPlaying })
  }

  @Test
  func `track switch uses engine-only stop, resets duration, and unplayable or failing switches clean up`() async {
    let backend = MockAudioBackend()
    let controller = MeshSeqPlaybackController(backend: backend, notificationCenter: NotificationCenter())
    let scope = MeshSeqPlaybackScope.room(UUID())
    let targetA = MeshSeqPlaybackTarget.message(id: UUID(), scope: scope)
    let targetB = MeshSeqPlaybackTarget.message(id: UUID(), scope: scope)
    let slowerSequence = "sq1:" + Base91.encode(Data([0x44, 20, 0x01, 60, 81, 4, 0x0F, 0x0F, 0x0F, 0x0F]))

    controller.play(target: targetA, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { await backend.startCount == 1 && controller.durationSeconds > 0 })
    let durationA = controller.durationSeconds
    let stopsBeforeSwitch = await backend.stopCount

    controller.play(target: targetB, canonicalText: slowerSequence, loop: false)
    #expect(controller.durationSeconds == 0)
    controller.seek(to: 0.5, for: targetB)
    #expect(await waitUntil { await backend.startCount >= 2 && controller.durationSeconds > durationA })
    #expect(await backend.stopPlaybackCount >= 1)
    #expect(await backend.stopCount == stopsBeforeSwitch)
    #expect(controller.currentPlaybackTime() >= controller.durationSeconds * 0.45)

    controller.play(target: targetA, canonicalText: Self.zeroDuration, loop: false)
    #expect(await waitUntil { !controller.isPlaying && controller.activeTarget == nil })
    #expect(await backend.stopCount > stopsBeforeSwitch)

    let stopsAfterUnplayable = await backend.stopCount
    await backend.setHoldStopAndDeactivate(true)
    await backend.setShouldThrowOnStart(true)
    controller.play(target: targetA, canonicalText: Self.ringtone, loop: false)
    await backend.waitForStopAndDeactivateEntry()
    await backend.setShouldThrowOnStart(false)
    controller.play(target: targetB, canonicalText: slowerSequence, loop: true)
    await backend.releaseStopAndDeactivate()
    #expect(await waitUntil { await backend.stopCount > stopsAfterUnplayable && controller.activeTarget == targetB && controller.isPlaying })
    #expect(controller.errorMessage == nil)
    controller.stop()
  }

  @Test
  func `multi-sequence message targets isolate index state while stop(ifMessageMatches:) stops all`() async {
    let backend = MockAudioBackend()
    let controller = MeshSeqPlaybackController(backend: backend, notificationCenter: NotificationCenter())
    let scope = MeshSeqPlaybackScope.chat(.channel(radioID: UUID(), channelIndex: 0))
    let sharedMessageID = UUID()
    let target0 = MeshSeqPlaybackTarget.message(id: sharedMessageID, index: 0, scope: scope)
    let target1 = MeshSeqPlaybackTarget.message(id: sharedMessageID, index: 1, scope: scope)

    controller.play(target: target0, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { await backend.startCount >= 1 && controller.isPlaying })
    #expect(controller.activeTarget == target0)

    controller.stop(ifTargetMatches: target1)
    #expect(controller.isPlaying == true)
    #expect(controller.activeTarget == target0)

    controller.toggleLoop(target: target1, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(controller.activeTarget == target0)
    #expect(controller.resolvedLoop(for: target0, defaultLoop: false) == false)
    #expect(controller.resolvedLoop(for: target1, defaultLoop: false) == true)

    controller.togglePlay(target: target1, canonicalText: Self.ringtone, defaultLoop: false)
    #expect(await waitUntil { controller.isPlaying && controller.activeTarget == target1 })
    #expect(controller.isLooping == true)
    #expect(controller.resolvedLoop(for: target0, defaultLoop: false) == false)

    controller.stop(ifMessageMatches: sharedMessageID)
    #expect(controller.isPlaying == false)
    #expect(controller.activeTarget == nil)

    controller.play(target: target0, canonicalText: Self.ringtone, loop: false)
    #expect(await waitUntil { controller.isPlaying && controller.activeTarget == target0 })
    controller.stop(ifMessageMatches: sharedMessageID)
    #expect(controller.isPlaying == false)
    #expect(controller.activeTarget == nil)
  }
}
