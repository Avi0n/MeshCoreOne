import Foundation

enum MeshSeqWaveformLoudness {
  static func amplitudeWeight(instrument: Int, pitch: Int, attack: Bool) -> Double {
    let index = (0..<MeshSeqInstrumentTables.instrumentCount).contains(instrument)
      ? instrument
      : MeshSeqInstrumentTables.defaultVoiceIndex
    let raw = spectralRatio(recipe: MeshSeqInstrumentTables.recipe(for: index), pitch: pitch, attack: attack)
    let reference = referenceWeights[index]
    guard reference > Pitch.minimumReferenceWeight else { return raw }
    return raw / reference
  }

  static func drumAmplitude(sound: Int) -> Double {
    guard measuredAmplitudes.indices.contains(sound) else { return measuredAmplitudes[measuredAmplitudes.count - 1] }
    return measuredAmplitudes[sound]
  }

  private static let referenceWeights: [Double] = (0..<MeshSeqInstrumentTables.instrumentCount).map { index in
    spectralRatio(recipe: MeshSeqInstrumentTables.recipe(for: index), pitch: Pitch.midiA4, attack: false)
  }

  private static let measuredAmplitudes: [Double] = measureDrumAmplitudes()

  private enum Pitch {
    static let concertAHz = 440.0
    static let midiA4 = 69
    static let semitonesPerOctave = 12.0
    static let minimumReferenceWeight = 0.000001
  }

  private enum Filter {
    static let nyquistFraction = 0.45
    static let maximumHarmonic = 8192
  }

  private enum DrumMeasure {
    static let windowSeconds = 0.05
  }

  private static func spectralRatio(recipe: MeshSeqInstrumentRecipe, pitch: Int, attack: Bool) -> Double {
    let fundamentalHz = Pitch.concertAHz * pow(2.0, Double(pitch - Pitch.midiA4) / Pitch.semitonesPerOctave)
    guard fundamentalHz > 0, fundamentalHz.isFinite else { return 0 }
    if recipe.isPitchedNoise {
      return pitchedNoiseAmplitude(fundamentalHz: fundamentalHz, recipe: recipe, attack: attack)
    }

    let cutoff = cutoffHz(fundamentalHz: fundamentalHz, recipe: recipe, attack: attack)
    let totalLevel = 1.0 + recipe.extraOscillators.reduce(0.0) { $0 + Double($1.level) }
    guard totalLevel > 0 else { return 0 }

    var weighted = 0.0
    var unweighted = 0.0
    addWaveform(
      recipe.waveform,
      fundamentalHz: fundamentalHz,
      level: 1.0 / totalLevel,
      cutoffHz: cutoff,
      bandpass: recipe.isBandpass,
      weightedPower: &weighted,
      unweightedPower: &unweighted
    )
    for extra in recipe.extraOscillators where extra.level > 0 {
      addWaveform(
        recipe.waveform,
        fundamentalHz: fundamentalHz * Double(extra.ratio),
        level: Double(extra.level) / totalLevel,
        cutoffHz: cutoff,
        bandpass: recipe.isBandpass,
        weightedPower: &weighted,
        unweightedPower: &unweighted
      )
    }
    guard unweighted > 0 else { return 0 }
    return sqrt(weighted / unweighted)
  }

  private static func pitchedNoiseAmplitude(
    fundamentalHz: Double,
    recipe: MeshSeqInstrumentRecipe,
    attack: Bool
  ) -> Double {
    let centerHz = cutoffHz(fundamentalHz: fundamentalHz, recipe: recipe, attack: attack) ?? fundamentalHz
    return MeshSeqAWeightFilter.amplitudeGain(frequencyHz: centerHz)
  }

  private static func cutoffHz(fundamentalHz: Double, recipe: MeshSeqInstrumentRecipe, attack: Bool) -> Double? {
    guard recipe.lowpassMultiplier > 0 else { return nil }
    let offset = recipe.isBandpass ? 0.0 : MeshSeqSynthConstants.lowpassOffsetHz
    let cut = min(
      MeshSeqSynthConstants.lowpassCeilingHz,
      fundamentalHz * Double(recipe.lowpassMultiplier) + offset
    )
    guard attack, recipe.filterEnvAmount != 0 else { return cut }
    let opened = cut * (1.0 + Double(recipe.filterEnvAmount))
    return min(
      MeshSeqSynthConstants.openedLowpassCeilingHz,
      max(MeshSeqSynthConstants.minimumCutoffHz, opened)
    )
  }

  private static func addWaveform(
    _ waveform: MeshSeqWaveform,
    fundamentalHz: Double,
    level: Double,
    cutoffHz: Double?,
    bandpass: Bool,
    weightedPower: inout Double,
    unweightedPower: inout Double
  ) {
    guard level > 0, fundamentalHz > 0, fundamentalHz.isFinite else { return }
    let nyquistHz = MeshSeqSynthConstants.defaultSampleRate * Filter.nyquistFraction
    switch waveform {
    case .sine:
      addPartial(
        frequencyHz: fundamentalHz,
        amplitude: level,
        cutoffHz: cutoffHz,
        bandpass: bandpass,
        nyquistHz: nyquistHz,
        weightedPower: &weightedPower,
        unweightedPower: &unweightedPower
      )
    case .sawtooth:
      addHarmonicSeries(
        fundamentalHz: fundamentalHz,
        level: level,
        oddOnly: false,
        inverseSquare: false,
        cutoffHz: cutoffHz,
        bandpass: bandpass,
        nyquistHz: nyquistHz,
        weightedPower: &weightedPower,
        unweightedPower: &unweightedPower
      )
    case .square:
      addHarmonicSeries(
        fundamentalHz: fundamentalHz,
        level: level,
        oddOnly: true,
        inverseSquare: false,
        cutoffHz: cutoffHz,
        bandpass: bandpass,
        nyquistHz: nyquistHz,
        weightedPower: &weightedPower,
        unweightedPower: &unweightedPower
      )
    case .triangle:
      addHarmonicSeries(
        fundamentalHz: fundamentalHz,
        level: level,
        oddOnly: true,
        inverseSquare: true,
        cutoffHz: cutoffHz,
        bandpass: bandpass,
        nyquistHz: nyquistHz,
        weightedPower: &weightedPower,
        unweightedPower: &unweightedPower
      )
    case let .harmonics(amplitudes):
      for (offset, amplitude) in amplitudes.enumerated() where amplitude > 0 {
        let harmonic = offset + 1
        guard harmonic <= Filter.maximumHarmonic else { break }
        addPartial(
          frequencyHz: fundamentalHz * Double(harmonic),
          amplitude: level * Double(amplitude),
          cutoffHz: cutoffHz,
          bandpass: bandpass,
          nyquistHz: nyquistHz,
          weightedPower: &weightedPower,
          unweightedPower: &unweightedPower
        )
      }
    }
  }

  private static func addHarmonicSeries(
    fundamentalHz: Double,
    level: Double,
    oddOnly: Bool,
    inverseSquare: Bool,
    cutoffHz: Double?,
    bandpass: Bool,
    nyquistHz: Double,
    weightedPower: inout Double,
    unweightedPower: inout Double
  ) {
    let step = oddOnly ? 2 : 1
    var harmonic = 1
    while harmonic <= Filter.maximumHarmonic {
      let frequencyHz = fundamentalHz * Double(harmonic)
      if frequencyHz >= nyquistHz { break }
      let harmonicScale = inverseSquare ? Double(harmonic * harmonic) : Double(harmonic)
      addPartial(
        frequencyHz: frequencyHz,
        amplitude: level / harmonicScale,
        cutoffHz: cutoffHz,
        bandpass: bandpass,
        nyquistHz: nyquistHz,
        weightedPower: &weightedPower,
        unweightedPower: &unweightedPower
      )
      harmonic += step
    }
  }

  private static func addPartial(
    frequencyHz: Double,
    amplitude: Double,
    cutoffHz: Double?,
    bandpass: Bool,
    nyquistHz: Double,
    weightedPower: inout Double,
    unweightedPower: inout Double
  ) {
    guard amplitude > 0, frequencyHz > 0, frequencyHz < nyquistHz else { return }
    let power = amplitude * amplitude
    let filter = cutoffHz.map { filterPowerGain(frequencyHz: frequencyHz, cutoffHz: $0, bandpass: bandpass) } ?? 1
    unweightedPower += power
    weightedPower += power * aWeightPowerGain(frequencyHz: frequencyHz) * filter
  }

  private static func aWeightPowerGain(frequencyHz: Double) -> Double {
    let amplitude = MeshSeqAWeightFilter.amplitudeGain(frequencyHz: frequencyHz)
    return amplitude * amplitude
  }

  private static func filterPowerGain(frequencyHz: Double, cutoffHz: Double, bandpass: Bool) -> Double {
    guard cutoffHz > 0, frequencyHz > 0 else { return 1 }
    let ratio = frequencyHz / cutoffHz
    if bandpass {
      let detune = ratio - (1.0 / ratio)
      return 1.0 / (1.0 + detune * detune)
    }
    let squared = ratio * ratio
    return 1.0 / (1.0 + squared * squared)
  }

  private static func measureDrumAmplitudes() -> [Double] {
    let sampleRate = MeshSeqSynthConstants.defaultSampleRate
    let prototype = MeshSeqAWeightFilter.calibrated(sampleRate: sampleRate)
    let noise = MeshSeqNoiseTable(sampleRate: sampleRate, deterministic: true).samples
    return (0..<MeshSeqDrumPattern.soundCount).map { sound in
      measuredDrumAmplitude(sound: sound, noise: noise, sampleRate: sampleRate, prototype: prototype)
    }
  }

  private static func measuredDrumAmplitude(
    sound: Int,
    noise: [Float],
    sampleRate: Double,
    prototype: MeshSeqAWeightFilter
  ) -> Double {
    var drum = MeshSeqActiveDrum(sound: sound, gain: 1, sampleRate: sampleRate, noiseOffset: 0)
    var filter = prototype
    let windowCount = max(1, Int((DrumMeasure.windowSeconds * sampleRate).rounded()))
    var ring = [Double](repeating: 0, count: windowCount)
    var cursor = 0
    var filled = 0
    var sumSquares = 0.0
    var maxMeanSquare = 0.0
    while !drum.isFinished {
      let weighted = filter.process(Double(drum.nextSample(noise: noise)))
      let squared = weighted * weighted
      if filled == windowCount {
        sumSquares -= ring[cursor]
      } else {
        filled += 1
      }
      ring[cursor] = squared
      sumSquares += squared
      if sumSquares < 0 { sumSquares = 0 }
      cursor += 1
      if cursor == windowCount { cursor = 0 }
      if filled == windowCount {
        maxMeanSquare = max(maxMeanSquare, sumSquares / Double(windowCount))
      }
    }
    if filled > 0, filled < windowCount {
      maxMeanSquare = max(maxMeanSquare, sumSquares / Double(filled))
    }
    return sqrt(maxMeanSquare)
  }
}
