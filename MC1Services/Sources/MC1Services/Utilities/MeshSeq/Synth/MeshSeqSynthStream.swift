import Foundation

public struct MeshSeqSynthStream: Sendable {
  private struct ScheduledVoice: Sendable {
    let sampleIndex: Int64
    let note: MeshSeqRenderPlan.PlannedNote
  }

  private struct ScheduledDrum: Sendable {
    let sampleIndex: Int64
    let hit: MeshSeqDrumHit
  }

  public let plan: MeshSeqRenderPlan
  public let sampleRate: Double
  public var isLooping: Bool
  public let trimGain: Float
  public let applySoftClip: Bool

  public private(set) var isFinished: Bool = false
  public private(set) var renderedFrames: Int64 = 0
  public var activeVoiceCount: Int {
    activeVoices.count
  }

  public var activeDrumCount: Int {
    activeDrums.count
  }

  private let noiseTable: MeshSeqNoiseTable
  private let maxOutputFrames: Int64?
  private let tailFadeFrames: Int
  private var timelineSample: Int64
  private var activeVoices: [MeshSeqActiveVoice] = []
  private var activeDrums: [MeshSeqActiveDrum] = []
  private var noiseSeedCounter: Int = 0

  public init(
    plan: MeshSeqRenderPlan,
    sampleRate: Double = MeshSeqSynthConstants.defaultSampleRate,
    loop: Bool = false,
    trimGain: Float = 1.0,
    applySoftClip: Bool = true,
    startTimeSeconds: Double = 0,
    maxOutputSeconds: Double? = nil
  ) {
    self.plan = plan
    self.sampleRate = max(8000, sampleRate)
    self.isLooping = loop
    self.trimGain = trimGain
    self.applySoftClip = applySoftClip
    self.noiseTable = MeshSeqNoiseTable(sampleRate: self.sampleRate, deterministic: true)
    self.tailFadeFrames = max(1, Int((MeshSeqSynthConstants.tailFadeSeconds * self.sampleRate).rounded()))

    if let maxOutputSeconds {
      self.maxOutputFrames = max(0, Int64((maxOutputSeconds * self.sampleRate).rounded()))
    } else {
      self.maxOutputFrames = nil
    }

    if !plan.isPlayable || self.maxOutputFrames == 0 {
      self.timelineSample = 0
      self.isFinished = true
    } else {
      let clampedStart = min(max(0, startTimeSeconds), plan.passDurationSeconds)
      self.timelineSample = Int64((clampedStart * self.sampleRate).rounded())
    }
  }

  public mutating func seek(to timeSeconds: Double) {
    activeVoices.removeAll(keepingCapacity: true)
    activeDrums.removeAll(keepingCapacity: true)
    renderedFrames = 0
    guard plan.isPlayable, maxOutputFrames != 0 else {
      timelineSample = 0
      isFinished = true
      return
    }
    let clamped = min(max(0, timeSeconds), plan.passDurationSeconds)
    timelineSample = Int64((clamped * sampleRate).rounded())
    isFinished = false
  }

  public mutating func renderNextChunk(frameCount: Int) -> [Float]? {
    guard !isFinished, frameCount > 0 else { return nil }
    var buffer = [Float](repeating: 0, count: frameCount)
    let written = renderChunk(into: &buffer)
    guard written > 0 else { return nil }
    if written < frameCount {
      buffer.removeLast(frameCount - written)
    }
    return buffer
  }

  public mutating func renderChunk(into buffer: inout [Float]) -> Int {
    guard !isFinished, !buffer.isEmpty else { return 0 }

    let passSamples = max(1, Int64((plan.passDurationSeconds * sampleRate).rounded()))
    let hardEndSample = computeHardStopSample(passSamples: passSamples)
    var framesToRender = buffer.count

    if let hardEndSample {
      let remainingTimeline = max(Int64(0), hardEndSample - timelineSample)
      framesToRender = min(framesToRender, Int(min(remainingTimeline, Int64(Int.max))))
    }
    if let maxOutputFrames {
      let remainingCap = max(Int64(0), maxOutputFrames - renderedFrames)
      framesToRender = min(framesToRender, Int(min(remainingCap, Int64(Int.max))))
    }

    guard framesToRender > 0 else {
      isFinished = true
      return 0
    }

    let windowStart = timelineSample
    let windowEnd = timelineSample + Int64(framesToRender)
    let (scheduledVoices, scheduledDrums) = collectTriggers(windowStart: windowStart, windowEnd: windowEnd)

    var voiceCursor = 0
    var drumCursor = 0
    let noise = noiseTable.samples

    for i in 0..<framesToRender {
      let currentSample = windowStart + Int64(i)

      while voiceCursor < scheduledVoices.count, scheduledVoices[voiceCursor].sampleIndex <= currentSample {
        spawnVoice(scheduledVoices[voiceCursor].note)
        voiceCursor += 1
      }

      while drumCursor < scheduledDrums.count, scheduledDrums[drumCursor].sampleIndex <= currentSample {
        spawnDrum(scheduledDrums[drumCursor].hit)
        drumCursor += 1
      }

      var voiceSum: Float = 0
      var voiceIdx = activeVoices.count - 1
      while voiceIdx >= 0 {
        voiceSum += activeVoices[voiceIdx].nextSample(noise: noise)
        if activeVoices[voiceIdx].isFinished {
          activeVoices.remove(at: voiceIdx)
        }
        voiceIdx -= 1
      }

      var drumSum: Float = 0
      var drumIdx = activeDrums.count - 1
      while drumIdx >= 0 {
        drumSum += activeDrums[drumIdx].nextSample(noise: noise)
        if activeDrums[drumIdx].isFinished {
          activeDrums.remove(at: drumIdx)
        }
        drumIdx -= 1
      }

      var mixed = (voiceSum + drumSum * plan.drumBusGain) * MeshSeqSynthConstants.outputGain * trimGain
      if applySoftClip {
        mixed = MeshSeqAudioCurves.softClip(mixed)
      }
      if !mixed.isFinite {
        mixed = 0
      }

      if let fadeFactor = stopFadeFactor(currentSample: currentSample, renderedIndex: i, hardEndSample: hardEndSample) {
        mixed *= fadeFactor
      }
      buffer[i] = mixed
    }

    timelineSample = windowEnd
    renderedFrames += Int64(framesToRender)

    let hitCap = maxOutputFrames.map { renderedFrames >= $0 } ?? false
    let hitHardEnd = hardEndSample.map { timelineSample >= $0 } ?? false
    let naturalIdleEnd = !isLooping && timelineSample >= passSamples && activeVoices.isEmpty && activeDrums.isEmpty
    if hitCap || hitHardEnd || naturalIdleEnd {
      isFinished = true
    }

    return framesToRender
  }

  private func computeHardStopSample(passSamples: Int64) -> Int64? {
    guard !isLooping else { return nil }
    let tailExtension = Int64((MeshSeqSynthConstants.maxTailExtensionSeconds * sampleRate).rounded())
    return passSamples + tailExtension
  }

  private func stopFadeFactor(currentSample: Int64, renderedIndex: Int, hardEndSample: Int64?) -> Float? {
    var factor: Float?
    if let hardEndSample {
      let dist = hardEndSample - currentSample
      if dist <= Int64(tailFadeFrames) {
        factor = Float(max(0, dist - 1)) / Float(tailFadeFrames)
      }
    }
    if let maxOutputFrames {
      let dist = maxOutputFrames - (renderedFrames + Int64(renderedIndex))
      if dist <= Int64(tailFadeFrames) {
        let capFactor = Float(max(0, dist - 1)) / Float(tailFadeFrames)
        factor = factor.map { min($0, capFactor) } ?? capFactor
      }
    }
    return factor
  }

  private func collectTriggers(windowStart: Int64, windowEnd: Int64) -> ([ScheduledVoice], [ScheduledDrum]) {
    guard plan.isPlayable else { return ([], []) }
    let passDuration = plan.passDurationSeconds
    let chunkStartSec = Double(windowStart) / sampleRate
    let chunkEndSec = Double(windowEnd) / sampleRate
    let firstPass = max(0, Int(floor(chunkStartSec / passDuration)))
    let maxPass = isLooping ? max(firstPass, Int(floor(max(0, chunkEndSec - 1e-9) / passDuration))) : 0

    guard firstPass <= maxPass else { return ([], []) }

    var voices: [ScheduledVoice] = []
    var drums: [ScheduledDrum] = []

    for passIndex in firstPass...maxPass {
      let passStartSec = Double(passIndex) * passDuration
      let localStartSec = chunkStartSec - passStartSec
      let localEndSec = chunkEndSec - passStartSec

      let startNoteIdx = lowerBoundNoteIndex(forLocalSeconds: max(0, localStartSec - 1e-6))
      for noteIdx in startNoteIdx..<plan.notes.count {
        let note = plan.notes[noteIdx]
        if note.startSeconds >= localEndSec + 1e-6 { break }
        let eventSample = Int64(((passStartSec + note.startSeconds) * sampleRate).rounded())
        if eventSample >= windowStart, eventSample < windowEnd {
          voices.append(ScheduledVoice(sampleIndex: eventSample, note: note))
        }
      }

      if plan.song.totalSteps > 0, plan.stepDurationSeconds > 0 {
        let approxStartStep = max(0, Int(floor(localStartSec / plan.stepDurationSeconds)) - 2)
        let approxEndStep = min(plan.song.totalSteps, Int(ceil(localEndSec / plan.stepDurationSeconds)) + 2)
        if approxStartStep < approxEndStep {
          plan.song.forEachDrumHit(in: approxStartStep..<approxEndStep) { hit in
            let hitSec = passStartSec + plan.song.swungStep(hit.step) * plan.stepDurationSeconds
            let eventSample = Int64((hitSec * sampleRate).rounded())
            if eventSample >= windowStart, eventSample < windowEnd {
              drums.append(ScheduledDrum(sampleIndex: eventSample, hit: hit))
            }
          }
        }
      }
    }

    voices.sort { $0.sampleIndex < $1.sampleIndex }
    drums.sort { lhs, rhs in
      if lhs.sampleIndex != rhs.sampleIndex { return lhs.sampleIndex < rhs.sampleIndex }
      return lhs.hit.sound < rhs.hit.sound
    }
    return (voices, drums)
  }

  private func lowerBoundNoteIndex(forLocalSeconds target: Double) -> Int {
    var low = 0
    var high = plan.notes.count
    while low < high {
      let mid = (low + high) / 2
      if plan.notes[mid].startSeconds < target {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low
  }

  private mutating func spawnVoice(_ note: MeshSeqRenderPlan.PlannedNote) {
    if activeVoices.count >= MeshSeqSynthConstants.maxActiveVoices {
      var weakestIdx = 0
      var weakestAmp = activeVoices[0].currentActivityEstimate
      for idx in 1..<activeVoices.count {
        let amp = activeVoices[idx].currentActivityEstimate
        if amp < weakestAmp {
          weakestAmp = amp
          weakestIdx = idx
        }
      }
      activeVoices.remove(at: weakestIdx)
    }

    noiseSeedCounter = (noiseSeedCounter &+ 997) & 0xFFFF
    let voice = MeshSeqActiveVoice(
      instrument: note.instrument,
      pitch: note.pitch,
      fromPitch: note.fromPitch,
      fastArp: note.fastArp,
      durationSeconds: note.durationSeconds,
      mixGain: note.mixGain,
      phaseOffset: note.phaseOffset,
      sampleRate: sampleRate,
      noiseOffset: noiseSeedCounter
    )
    activeVoices.append(voice)
  }

  private mutating func spawnDrum(_ hit: MeshSeqDrumHit) {
    if activeDrums.count >= MeshSeqSynthConstants.maxActiveDrums {
      var weakestIdx = 0
      var weakestAmp = activeDrums[0].currentActivityEstimate
      for idx in 1..<activeDrums.count {
        let amp = activeDrums[idx].currentActivityEstimate
        if amp < weakestAmp {
          weakestAmp = amp
          weakestIdx = idx
        }
      }
      activeDrums.remove(at: weakestIdx)
    }

    noiseSeedCounter = (noiseSeedCounter &+ 613) & 0xFFFF
    let gain: Float = hit.isSoft ? MeshSeqSynthConstants.softHitGain : 1.0
    let drum = MeshSeqActiveDrum(
      sound: hit.sound,
      gain: gain,
      sampleRate: sampleRate,
      noiseOffset: noiseSeedCounter
    )
    activeDrums.append(drum)
  }
}
