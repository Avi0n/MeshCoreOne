import AVFoundation
import Foundation
import OSLog

protocol MeshSeqAudioBackend: Sendable {
  func start(sampleRate: Double) async throws
  func scheduleChunk(_ samples: [Float]) async throws
  func stopPlayback() async
  func stopAndDeactivate() async
  func currentPlaybackSampleTime() async -> Int64?
}

actor AVAudioMeshSeqBackend: MeshSeqAudioBackend {
  private static let defaultSampleRate: Double = 44100

  private let logger = Logger(subsystem: "com.mc1", category: "MeshSeqAudio")
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var format: AVAudioFormat?
  private var sampleRate: Double = AVAudioMeshSeqBackend.defaultSampleRate
  private var sessionActive = false

  func start(sampleRate: Double) async throws {
    teardownEngine(deactivateSession: false)

    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, options: [])
      try session.setActive(true)
      sessionActive = true
    } catch {
      teardownSessionIfNeeded()
      throw error
    }

    guard let audioFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: sampleRate,
      channels: 1,
      interleaved: false
    ) else {
      teardownEngine(deactivateSession: true)
      throw CocoaError(.fileReadCorruptFile)
    }

    let audioEngine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    audioEngine.attach(player)
    audioEngine.connect(player, to: audioEngine.mainMixerNode, format: audioFormat)

    do {
      try audioEngine.start()
    } catch {
      audioEngine.stop()
      teardownSessionIfNeeded()
      throw error
    }

    self.engine = audioEngine
    self.playerNode = player
    self.format = audioFormat
    self.sampleRate = sampleRate
  }

  func scheduleChunk(_ samples: [Float]) async throws {
    guard let playerNode, let format, !samples.isEmpty else { return }
    let frameCount = AVAudioFrameCount(samples.count)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
    buffer.frameLength = frameCount
    if let channelData = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { source in
        guard let base = source.baseAddress else { return }
        channelData.update(from: base, count: samples.count)
      }
    }
    enqueueBuffer(buffer, on: playerNode)
    if !playerNode.isPlaying {
      playerNode.play()
    }
  }

  /// Keeps synchronous overload resolution so AVAudioPlayerNode.scheduleBuffer does not await completion.
  private func enqueueBuffer(_ buffer: AVAudioPCMBuffer, on playerNode: AVAudioPlayerNode) {
    playerNode.scheduleBuffer(buffer, at: nil, options: [])
  }

  func stopPlayback() async {
    teardownEngine(deactivateSession: false)
  }

  func stopAndDeactivate() async {
    teardownEngine(deactivateSession: true)
  }

  func currentPlaybackSampleTime() async -> Int64? {
    guard let playerNode,
          playerNode.isPlaying,
          let nodeTime = playerNode.lastRenderTime,
          let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
      return nil
    }
    let latencySamples = Int64((AVAudioSession.sharedInstance().outputLatency * sampleRate).rounded())
    return max(0, playerTime.sampleTime - latencySamples)
  }

  private func teardownEngine(deactivateSession: Bool) {
    playerNode?.stop()
    if let engine {
      engine.stop()
      engine.reset()
    }
    playerNode = nil
    engine = nil
    format = nil
    if deactivateSession {
      teardownSessionIfNeeded()
    }
  }

  private func teardownSessionIfNeeded() {
    guard sessionActive else { return }
    sessionActive = false
    do {
      try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    } catch {
      logger.debug("Audio session deactivation returned non-fatal error: \(error.localizedDescription)")
    }
  }
}
