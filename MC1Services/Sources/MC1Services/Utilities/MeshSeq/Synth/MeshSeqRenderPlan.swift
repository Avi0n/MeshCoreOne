import Foundation

public struct MeshSeqRenderPlan: Sendable {
  public struct FastArp: Sendable, Equatable {
    public let stepSeconds: Double
    public let semitoneOffsets: [Int]

    public init(stepSeconds: Double, semitoneOffsets: [Int]) {
      self.stepSeconds = stepSeconds
      self.semitoneOffsets = semitoneOffsets
    }
  }

  public struct PlannedNote: Sendable {
    public let startSeconds: Double
    public let durationSeconds: Double
    public let pitch: Int
    public let fromPitch: Int?
    public let instrument: Int
    public let phaseOffset: Double
    public let mixGain: Float
    public let fastArp: FastArp?
  }

  public let song: MeshSeqSong
  public let notes: [PlannedNote]
  public let passDurationSeconds: Double
  public let stepDurationSeconds: Double
  public let drumBusGain: Float

  public var isPlayable: Bool {
    passDurationSeconds > 0
  }

  public init(song: MeshSeqSong) {
    self.song = song
    let stepSec = song.stepDurationSeconds
    self.stepDurationSeconds = stepSec
    self.passDurationSeconds = song.totalSteps > 0 ? song.swungStep(song.totalSteps) * stepSec : 0
    self.drumBusGain = MeshSeqSynthConstants.drumLevel * Float(MeshSeqSong.levelGain(for: song.drums.level))

    let (busGain, voiceShares) = song.mixFactors()
    let fastArps = song.fastArpGroupMap()
    let hasSwing = song.swingUnit > 0
    let phaseOffsets = MeshSeqInstrumentTables.voicePhaseOffsets

    var planned: [PlannedNote] = []
    for (voiceIndex, voice) in song.voices.enumerated() {
      if fastArps.suppressedMembers.contains(voiceIndex) { continue }
      let voiceGain = Float(busGain * MeshSeqSong.levelGain(for: voice.level) * voiceShares[voiceIndex])
      let phaseOffset = voiceIndex < phaseOffsets.count ? phaseOffsets[voiceIndex] : 0

      if let fastGroup = fastArps.leaders[voiceIndex] {
        let groupNotes = fastGroup.members.flatMap { memberIndex in
          (memberIndex >= 0 && memberIndex < song.voices.count) ? song.voices[memberIndex].notes : []
        }
        let segments = MeshSeqSong.heldSegments(from: groupNotes)
        let stepSeconds = max(
          MeshSeqSynthConstants.minimumFastArpStepSeconds,
          Double(fastGroup.stepMs) / MeshSeqSynthConstants.millisecondsPerSecond
        )
        for segment in segments {
          guard let basePitch = segment.pitches.first else { continue }
          let startSec = song.swungStep(segment.startStep) * stepSec
          let durSec = hasSwing
            ? (song.swungStep(segment.startStep + segment.lengthSteps) - song.swungStep(segment.startStep)) * stepSec
            : Double(segment.lengthSteps) * stepSec
          planned.append(PlannedNote(
            startSeconds: startSec,
            durationSeconds: max(MeshSeqSynthConstants.minimumFastArpStepSeconds, durSec),
            pitch: basePitch,
            fromPitch: nil,
            instrument: voice.instrument,
            phaseOffset: phaseOffset,
            mixGain: voiceGain,
            fastArp: FastArp(
              stepSeconds: stepSeconds,
              semitoneOffsets: segment.pitches.map { $0 - basePitch }
            )
          ))
        }
        continue
      }

      guard !voice.notes.isEmpty else { continue }
      let glides = song.glideFromPitches(for: voiceIndex)

      for (noteIndex, note) in voice.notes.enumerated() {
        let startSec = song.swungStep(note.startStep) * stepSec
        let durSec = hasSwing
          ? (song.swungStep(note.startStep + note.lengthSteps) - song.swungStep(note.startStep)) * stepSec
          : Double(note.lengthSteps) * stepSec
        let fromPitch = noteIndex < glides.count ? glides[noteIndex] : nil
        planned.append(PlannedNote(
          startSeconds: startSec,
          durationSeconds: max(MeshSeqSynthConstants.minimumFastArpStepSeconds, durSec),
          pitch: note.pitch,
          fromPitch: fromPitch,
          instrument: voice.instrument,
          phaseOffset: phaseOffset,
          mixGain: voiceGain,
          fastArp: nil
        ))
      }
    }

    planned.sort { lhs, rhs in
      if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
      return lhs.pitch < rhs.pitch
    }
    self.notes = planned
  }

  public func estimateHeadroomGain(
    sampleRate: Double = MeshSeqSynthConstants.headroomSampleRate,
    maxScanSeconds: Double = MeshSeqSynthConstants.maxHeadroomScanSeconds,
    isCancelled: () -> Bool = { false }
  ) -> Float {
    guard isPlayable, sampleRate > 0 else { return 1.0 }
    let scanSeconds = min(passDurationSeconds + MeshSeqSynthConstants.maxTailExtensionSeconds, maxScanSeconds)
    var stream = MeshSeqSynthStream(
      plan: self,
      sampleRate: sampleRate,
      loop: false,
      trimGain: 1.0,
      applySoftClip: false,
      maxOutputSeconds: scanSeconds
    )

    let sliceFrames = max(1, Int(sampleRate.rounded()))
    var buffer = [Float](repeating: 0, count: sliceFrames)
    var peak: Float = 0

    while !stream.isFinished {
      if isCancelled() { return 1.0 }
      let written = stream.renderChunk(into: &buffer)
      if written == 0 { break }
      for i in 0..<written {
        let magnitude = abs(buffer[i])
        if magnitude > peak {
          peak = magnitude
        }
      }
    }

    let adjusted = peak * MeshSeqSynthConstants.headroomMargin
    if adjusted > MeshSeqSynthConstants.headroomCeiling, adjusted > 0 {
      return MeshSeqSynthConstants.headroomCeiling / adjusted
    }
    return 1.0
  }
}
