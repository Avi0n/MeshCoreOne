import Foundation

extension MeshSeqV4Decoder {
  private enum WaveformMetrics {
    static let maxVisualSustain: Double = 0.35
    static let minimumDecaySeconds: Double = 0.08
    static let decayTimeScale: Double = 0.45
    static let sustainScale: Double = 0.55
    static let softDrumScale: Double = .init(MeshSeqSynthConstants.softHitGain)
    static let defaultDrumWeight: Double = 0.22
    static let drumWeights: [Double] = [1.15, 0.95, 0.22, 0.45, 0.80, 0.22, 0.22, 0.95]
    static let bucketEndEpsilon: Double = 0.0001
  }

  static func decodeHeaderOnly(from data: Data) throws -> MeshSeqSong {
    let bytes = Array(data)
    var header = try parseHeader(bytes)
    header.song.message = extractTitleMessage(from: data)
    return header.song
  }

  static func makeSummary(song: MeshSeqSong, payloadByteCount: Int, canonicalText: String) -> MeshSeqSummary {
    let activeVoices = song.voices.filter { !$0.notes.isEmpty }
    let hasDrums = song.effectiveDrumOrder != nil
    let bars = buildWaveformBars(song: song, barCount: waveformBarCount)
    return MeshSeqSummary(
      canonicalText: canonicalText,
      payloadByteCount: payloadByteCount,
      durationSeconds: song.durationSeconds,
      isPlayable: song.isPlayable,
      bpm: song.bpm,
      meterLabel: song.meterDisplayString,
      voiceCount: activeVoices.count,
      hasDrums: hasDrums,
      loopByDefault: song.loopsByDefault,
      message: song.message,
      waveformBars: bars
    )
  }

  private static func buildWaveformBars(song: MeshSeqSong, barCount: Int) -> [Float] {
    let totalSteps = song.totalSteps
    let totalSwung = song.swungStep(totalSteps)
    let stepSeconds = song.stepDurationSeconds
    guard totalSteps > 0, barCount > 0, totalSwung > 0, stepSeconds > 0 else { return [] }

    let (busGain, voiceShares) = song.mixFactors()
    let fastArps = song.fastArpGroupMap()
    let bucketSteps = totalSwung / Double(barCount)
    var energySquared = Array(repeating: 0.0, count: barCount)

    for (voiceIndex, voice) in song.voices.enumerated() {
      if fastArps.suppressedMembers.contains(voiceIndex) { continue }
      let notes: [MeshSeqNote]
      if let fastGroup = fastArps.leaders[voiceIndex] {
        let combined = fastGroup.members.flatMap { memberIndex in
          (memberIndex >= 0 && memberIndex < song.voices.count) ? song.voices[memberIndex].notes : []
        }
        notes = MeshSeqSong.heldSegments(from: combined).map {
          MeshSeqNote(startStep: $0.startStep, lengthSteps: $0.lengthSteps, pitch: $0.pitches[0])
        }
      } else {
        notes = voice.notes
      }
      guard !notes.isEmpty else { continue }
      let voiceGain = busGain * voiceShares[voiceIndex] * MeshSeqSong.levelGain(for: voice.level)
      let recipe = MeshSeqInstrumentTables.recipe(for: voice.instrument)
      let decaySteps = max(WaveformMetrics.minimumDecaySeconds, Double(recipe.decay)) * WaveformMetrics.decayTimeScale / stepSeconds
      accumulateVoiceEnergy(
        notes,
        song: song,
        voiceGain: voiceGain,
        sustain: min(Double(recipe.sustain), WaveformMetrics.maxVisualSustain),
        decaySteps: decaySteps,
        bucketSteps: bucketSteps,
        into: &energySquared
      )
    }

    if song.effectiveDrumOrder != nil, song.patternSteps > 0 {
      let drumGain = MeshSeqSong.levelGain(for: song.drums.level)
      song.forEachDrumHit(in: 0..<totalSteps) { hit in
        let bucket = min(barCount - 1, max(0, Int((song.swungStep(hit.step) / totalSwung) * Double(barCount))))
        let weight = hit.sound < WaveformMetrics.drumWeights.count ? WaveformMetrics.drumWeights[hit.sound] : WaveformMetrics.defaultDrumWeight
        let contribution = drumGain * weight * (hit.isSoft ? WaveformMetrics.softDrumScale : 1.0)
        energySquared[bucket] += contribution * contribution
      }
    }

    let energies = energySquared.map(sqrt)
    guard let maxEnergy = energies.max(), maxEnergy > 0 else {
      return Array(repeating: Float(0), count: barCount)
    }
    return energies.map { Float($0 / maxEnergy) }
  }

  private static func accumulateVoiceEnergy(
    _ notes: [MeshSeqNote],
    song: MeshSeqSong,
    voiceGain: Double,
    sustain: Double,
    decaySteps: Double,
    bucketSteps: Double,
    into energySquared: inout [Double]
  ) {
    let barCount = energySquared.count
    for note in notes {
      let noteStart = song.swungStep(note.startStep)
      let noteEnd = song.swungStep(note.startStep + note.lengthSteps)
      let firstBucket = min(barCount - 1, max(0, Int(floor(noteStart / bucketSteps))))
      let lastBucket = min(barCount - 1, max(firstBucket, Int(floor(max(noteStart, noteEnd - WaveformMetrics.bucketEndEpsilon) / bucketSteps))))

      for bucket in firstBucket...lastBucket {
        let overlapStart = max(Double(bucket) * bucketSteps, noteStart)
        let overlapEnd = min(Double(bucket + 1) * bucketSteps, noteEnd)
        let overlap = max(0.0, overlapEnd - overlapStart) / bucketSteps
        guard overlap > 0 else { continue }

        let isOnset = bucket == firstBucket
        let elapsedSteps = max(0.0, (overlapStart + overlapEnd) * 0.5 - noteStart)
        let adsr = sustain + (1.0 - sustain) * exp(-elapsedSteps / decaySteps)
        let envelope = isOnset ? 1.0 : WaveformMetrics.sustainScale * adsr
        let contribution = voiceGain * envelope * overlap
        energySquared[bucket] += contribution * contribution
      }
    }
  }
}
