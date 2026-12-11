import Foundation
@testable import MC1Services
import Testing

@Suite("MeshSeq reference parity")
struct MeshSeqReferenceParityTests {
  @Test
  func `harmonic wavetables peak at unity`() {
    #expect(!MeshSeqWaveTableBank.harmonicTables.isEmpty)
    for (index, table) in MeshSeqWaveTableBank.harmonicTables {
      let peak = table.dropLast().reduce(Float(0)) { max($0, abs($1)) }
      #expect(abs(peak - 1) < ParityLimits.harmonicPeak, "instrument \(index) peak \(peak)")
    }
  }

  @Test
  func `lowpass and highpass interpret Q in decibels`() {
    let sampleRate = MeshSeqSynthConstants.defaultSampleRate
    let frequency = 1000.0
    let q = 12.0
    for kind in [MeshSeqBiquad.Kind.lowpass, .highpass] {
      let resonant = ReferenceBiquad.steadyGain(
        kind: kind,
        frequency: frequency,
        q: q,
        tone: frequency,
        sampleRate: sampleRate
      )
      #expect(abs(resonant - q) < ParityLimits.biquadGainDB)
      #expect(abs(resonant - ParityLimits.linearResonantGainDB) > ParityLimits.biquadGainSeparationDB)
    }

    let bandSide = ReferenceBiquad.steadyGain(
      kind: .bandpass,
      frequency: frequency,
      q: q,
      tone: ParityLimits.bandpassProbeFrequency,
      sampleRate: sampleRate
    )
    #expect(abs(bandSide - ParityLimits.linearBandpassProbeDB) < ParityLimits.biquadGainDB)
    #expect(abs(bandSide - ParityLimits.decibelBandpassProbeDB) > ParityLimits.biquadGainSeparationDB)

    var lowpass = MeshSeqBiquad(kind: .lowpass, frequency: frequency, q: 0, sampleRate: sampleRate)
    var highpass = MeshSeqBiquad(kind: .highpass, frequency: frequency, q: 0, sampleRate: sampleRate)
    var lowpassOut: Float = 0
    var highpassOut: Float = 0
    for _ in 0..<ParityLimits.biquadSettleSamples {
      lowpassOut = lowpass.process(1)
      highpassOut = highpass.process(1)
    }
    #expect(abs(lowpassOut - 1) < ParityLimits.biquadSteadyState)
    #expect(abs(highpassOut) < ParityLimits.biquadSteadyState)
  }

  @Test
  func `pickup and swing passes start at zero and do not drift across loops`() {
    let aligned = PickupSwingSong.make(customBarSteps: nil, noteLength: 4)
    let shortened = PickupSwingSong.make(customBarSteps: 5, noteLength: 3)
    assertPassOrigin(aligned, expectStraightSpan: true)
    assertPassOrigin(shortened, expectStraightSpan: false)
    assertLoopOnsets(aligned)
    assertLoopOnsets(shortened)
  }

  @Test(.timeLimit(.minutes(2)))
  func `rendered audio matches the frozen WebKit reference`() throws {
    let fixture = try SynthReferenceFile.load()
    try assertSineSpectrum(fixture)
    #expect(fixture.instruments.count == MeshSeqInstrumentTables.instrumentCount)
    #expect(fixture.drums.count == MeshSeqDrumPattern.soundCount)
    var misses = instrumentMisses(fixture)
    misses += drumMisses(fixture)
    misses += try songMisses(fixture)
    let worst = misses.sorted { $0.excess > $1.excess }.prefix(ParityLimits.reportedMisses)
    let summary = worst.map(\.message).joined(separator: "\n")
    #expect(misses.isEmpty, Comment(rawValue: "\(misses.count) mismatches\n\(summary)"))
  }
}

private func assertPassOrigin(_ song: MeshSeqSong, expectStraightSpan: Bool) {
  let plan = MeshSeqRenderPlan(song: song)
  let straight = Double(song.totalSteps) * song.stepDurationSeconds
  let swungSpan = (song.swungStep(song.totalSteps) - plan.swungOriginSteps) * song.stepDurationSeconds
  #expect(song.durationSeconds == straight)
  #expect(plan.passDurationSeconds == swungSpan)
  #expect(plan.notes.first?.startSeconds == 0)
  if expectStraightSpan {
    #expect(abs(plan.passDurationSeconds - straight) < ParityLimits.passEqualitySeconds)
  } else {
    #expect(abs(plan.passDurationSeconds - straight) > ParityLimits.passSeparationSeconds)
  }
}

private func assertLoopOnsets(_ song: MeshSeqSong) {
  let plan = MeshSeqRenderPlan(song: song)
  let sampleRate = MeshSeqSynthConstants.defaultSampleRate
  let rendered = ReferenceRender.render(
    song: song,
    sampleRate: sampleRate,
    seconds: plan.passDurationSeconds * ParityLimits.loopPassCount,
    loop: true
  )
  let onset = ReferenceSpectrum.onsetSeconds(
    samples: rendered,
    sampleRate: sampleRate,
    threshold: Double(ParityLimits.loopOnsetAmplitude)
  )
  let firstPeak = ReferenceSpectrum.peakTime(samples: rendered, sampleRate: sampleRate, start: 0, duration: ParityLimits.loopPeakWindowSeconds)
  let secondPeak = ReferenceSpectrum.peakTime(
    samples: rendered,
    sampleRate: sampleRate,
    start: plan.passDurationSeconds,
    duration: ParityLimits.loopPeakWindowSeconds
  )
  #expect((onset ?? 1) < ParityLimits.loopFirstOnsetSeconds)
  guard let firstPeak, let secondPeak else {
    #expect(firstPeak != nil)
    #expect(secondPeak != nil)
    return
  }
  #expect(abs((secondPeak - firstPeak) - plan.passDurationSeconds) < ParityLimits.loopDriftSeconds)
}

private func assertSineSpectrum(_ fixture: SynthReferenceFile) throws {
  let frames = Int((fixture.captureSeconds * fixture.sampleRate).rounded(.up))
  var samples = [Float](repeating: 0, count: frames)
  let radians = 2 * Double.pi * fixture.sineCheck.frequency / fixture.sampleRate
  for index in samples.indices {
    samples[index] = Float(sin(radians * Double(index)))
  }
  let metrics = ReferenceSpectrum.metrics(
    samples: samples,
    sampleRate: fixture.sampleRate,
    fftSize: fixture.fftSize,
    offsetSeconds: fixture.fftOffsetSeconds,
    edges: fixture.bandEdgesHz
  )
  #expect(abs(metrics.rmsDB - fixture.sineCheck.rmsDB) < ParityLimits.sineRMSDB)
  #expect(metrics.bands.count == fixture.sineCheck.bands.count)
  for (actual, expected) in zip(metrics.bands, fixture.sineCheck.bands) {
    try #require(abs(actual - expected) < ParityLimits.sineBand)
  }
}

private func instrumentMisses(_ fixture: SynthReferenceFile) -> [ParityMiss] {
  var misses: [ParityMiss] = []
  for entry in fixture.instruments {
    let recipe = MeshSeqInstrumentTables.recipe(for: entry.index)
    if entry.noise != recipe.isPitchedNoise {
      misses.append(ParityMiss(excess: 1, message: "instrument \(entry.index) noise flag"))
    }
    let rendered = ReferenceRender.render(
      song: instrumentSong(entry.index, fixture: fixture),
      sampleRate: fixture.sampleRate,
      seconds: fixture.captureSeconds,
      loop: false
    )
    let metrics = ReferenceSpectrum.metrics(
      samples: rendered,
      sampleRate: fixture.sampleRate,
      fftSize: fixture.fftSize,
      offsetSeconds: fixture.fftOffsetSeconds,
      edges: fixture.bandEdgesHz
    )
    let limits = levelLimits(recipe: recipe, noise: entry.noise)
    let label = "instrument \(entry.index) \(waveformLabel(recipe.waveform))"
    recordLevel(&misses, label: label, actual: metrics, expectedRMS: entry.rmsDB, expectedPeak: entry.peakDB, expectedBands: entry.bands, limits: limits)
  }
  return misses
}

private func drumMisses(_ fixture: SynthReferenceFile) -> [ParityMiss] {
  var misses: [ParityMiss] = []
  for entry in fixture.drums {
    let rendered = ReferenceRender.render(
      song: drumSong(entry.index, fixture: fixture),
      sampleRate: fixture.sampleRate,
      seconds: fixture.captureSeconds,
      loop: false
    )
    let metrics = ReferenceSpectrum.metrics(
      samples: rendered,
      sampleRate: fixture.sampleRate,
      fftSize: fixture.fftSize,
      offsetSeconds: fixture.fftOffsetSeconds,
      edges: fixture.bandEdgesHz
    )
    let tonal = ParityLimits.tonalDrumSounds.contains(entry.index)
    let limits = tonal ? ParityLimits.tonal : ParityLimits.noise
    recordLevel(&misses, label: "drum \(entry.index)", actual: metrics, expectedRMS: entry.rmsDB, expectedPeak: entry.peakDB, expectedBands: entry.bands, limits: limits)
  }
  return misses
}

private func songMisses(_ fixture: SynthReferenceFile) throws -> [ParityMiss] {
  var misses: [ParityMiss] = []
  for entry in fixture.songs {
    let song = try MeshSeqCodec.decodeSong(from: entry.text)
    let plan = MeshSeqRenderPlan(song: song)
    let passDelta = abs(plan.passDurationSeconds - entry.passSeconds)
    if passDelta > ParityLimits.songPassSeconds {
      misses.append(ParityMiss(excess: passDelta, message: "\(entry.name) pass \(plan.passDurationSeconds) vs \(entry.passSeconds)"))
    }
    let headroom = Double(plan.estimateHeadroomGain())
    if entry.headroom > 0, headroom > 0 {
      let decibels = abs(20 * log10(headroom / entry.headroom))
      if decibels > ParityLimits.songHeadroomDB {
        misses.append(ParityMiss(excess: decibels, message: "\(entry.name) headroom \(headroom) vs \(entry.headroom)"))
      }
    } else {
      misses.append(ParityMiss(excess: 1, message: "\(entry.name) headroom \(headroom) vs \(entry.headroom)"))
    }
    let rendered = ReferenceRender.render(
      song: song,
      sampleRate: fixture.songSampleRate,
      seconds: fixture.songCaptureSeconds,
      loop: false
    )
    if let onset = ReferenceSpectrum.onsetSeconds(samples: rendered, sampleRate: fixture.songSampleRate, threshold: fixture.onsetThreshold) {
      let onsetDelta = abs(onset - entry.onsetSeconds)
      if onsetDelta > ParityLimits.songOnsetSeconds {
        misses.append(ParityMiss(excess: onsetDelta, message: "\(entry.name) onset \(onset) vs \(entry.onsetSeconds)"))
      }
    } else {
      misses.append(ParityMiss(excess: 1, message: "\(entry.name) produced no onset"))
    }
    let windows = ReferenceSpectrum.windowRMSDB(samples: rendered, sampleRate: fixture.songSampleRate, windowSeconds: fixture.songWindowSeconds)
    if windows.count != entry.windowRMSDB.count {
      misses.append(ParityMiss(excess: Double(abs(windows.count - entry.windowRMSDB.count)), message: "\(entry.name) windows \(windows.count) vs \(entry.windowRMSDB.count)"))
    }
    for (index, pair) in zip(windows, entry.windowRMSDB).enumerated() {
      if pair.0 < ParityLimits.skippedWindowDB, pair.1 < ParityLimits.skippedWindowDB { continue }
      let limit = min(pair.0, pair.1) < ParityLimits.quietComparisonDB
        ? ParityLimits.quietSongWindowDB
        : ParityLimits.songWindowDB
      let delta = abs(pair.0 - pair.1)
      if delta > limit {
        misses.append(ParityMiss(excess: delta - limit, message: "\(entry.name) window \(index) \(pair.0) vs \(pair.1)"))
      }
    }
  }
  return misses
}

private func recordLevel(
  _ misses: inout [ParityMiss],
  label: String,
  actual: ReferenceSpectrum.Metrics,
  expectedRMS: Double,
  expectedPeak: Double,
  expectedBands: [Double],
  limits: LevelLimits
) {
  let rmsDelta = abs(actual.rmsDB - expectedRMS)
  if rmsDelta > limits.rmsDB {
    misses.append(ParityMiss(excess: rmsDelta - limits.rmsDB, message: "\(label) rms \(actual.rmsDB) vs \(expectedRMS)"))
  }
  let peakDelta = abs(actual.peakDB - expectedPeak)
  if peakDelta > limits.peakDB {
    misses.append(ParityMiss(excess: peakDelta - limits.peakDB, message: "\(label) peak \(actual.peakDB) vs \(expectedPeak)"))
  }
  for (index, pair) in zip(actual.bands, expectedBands).enumerated() {
    let delta = abs(pair.0 - pair.1)
    if delta > limits.band {
      misses.append(ParityMiss(excess: delta - limits.band, message: "\(label) band \(index) \(pair.0) vs \(pair.1)"))
    }
  }
}

private func instrumentSong(_ index: Int, fixture: SynthReferenceFile) -> MeshSeqSong {
  let step = 60.0 / Double(fixture.tempoBPM) / Double(fixture.stepsPerQuarter)
  let length = max(1, Int((fixture.noteSeconds / step).rounded()))
  return MeshSeqSong(
    stepsPerQuarter: fixture.stepsPerQuarter,
    bpm: fixture.tempoBPM,
    voices: [
      MeshSeqVoice(
        lowestNote: fixture.midiNote,
        instrument: index,
        notes: [MeshSeqNote(startStep: 0, lengthSteps: length, pitch: fixture.midiNote)]
      )
    ],
    drums: MeshSeqDrums(bars: 1, patterns: [MeshSeqDrumPattern()])
  )
}

private func drumSong(_ sound: Int, fixture: SynthReferenceFile) -> MeshSeqSong {
  var hits = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
  hits[sound] = [0]
  let step = 60.0 / Double(fixture.tempoBPM) / Double(fixture.stepsPerQuarter)
  let bar = MeshSeqSong.standardBeatsPerBar * fixture.stepsPerQuarter
  let stepsNeeded = Int((fixture.captureSeconds / step).rounded(.up)) + 1
  let bars = max(1, (stepsNeeded + bar - 1) / bar)
  return MeshSeqSong(
    stepsPerQuarter: fixture.stepsPerQuarter,
    bpm: fixture.tempoBPM,
    drums: MeshSeqDrums(bars: bars, patterns: [MeshSeqDrumPattern(hitsBySound: hits)])
  )
}

private func levelLimits(recipe: MeshSeqInstrumentRecipe, noise: Bool) -> LevelLimits {
  if noise { return ParityLimits.noise }
  switch recipe.waveform {
  case .sawtooth, .square:
    return ParityLimits.polyBLEP
  case .sine, .triangle, .harmonics:
    return ParityLimits.tonal
  }
}

private func waveformLabel(_ waveform: MeshSeqWaveform) -> String {
  switch waveform {
  case .sine:
    "sine"
  case .square:
    "square"
  case .sawtooth:
    "saw"
  case .triangle:
    "triangle"
  case .harmonics:
    "harmonics"
  }
}

private struct ParityMiss {
  let excess: Double
  let message: String
}

private struct LevelLimits {
  let rmsDB: Double
  let peakDB: Double
  let band: Double
}

private enum ParityLimits {
  static let tonal = LevelLimits(rmsDB: 1.5, peakDB: 2.5, band: 0.08)
  static let polyBLEP = LevelLimits(rmsDB: 2, peakDB: 2.5, band: 0.08)
  static let noise = LevelLimits(rmsDB: 4, peakDB: 6, band: 0.15)
  static let tonalDrumSounds: Set<Int> = [0, 5, 6]
  static let harmonicPeak: Float = 1e-5
  static let biquadGainDB = 0.5
  static let biquadGainSeparationDB = 4.0
  static let linearResonantGainDB = 21.6
  static let bandpassProbeFrequency = 1200.0
  static let linearBandpassProbeDB = -13.1
  static let decibelBandpassProbeDB = -5.0
  static let biquadSteadyState: Float = 0.02
  static let biquadSettleSamples = 8000
  static let passEqualitySeconds = 0.000_001
  static let passSeparationSeconds = 0.01
  static let loopPassCount = 2.25
  static let loopOnsetAmplitude: Float = 0.02
  static let loopFirstOnsetSeconds = 0.005
  static let loopDriftSeconds = 0.002
  static let loopPeakWindowSeconds = 0.02
  static let sineRMSDB = 0.05
  static let sineBand = 0.001
  static let songPassSeconds = 0.001
  static let songHeadroomDB = 3.0
  static let songOnsetSeconds = 0.02
  static let songWindowDB = 3.5
  static let quietComparisonDB = -40.0
  static let quietSongWindowDB = 8.0
  static let skippedWindowDB = -55.0
  static let reportedMisses = 12
  static let amplitudeFloor = 1e-12
}

private enum PickupSwingSong {
  static func make(customBarSteps: Int?, noteLength: Int) -> MeshSeqSong {
    var hits = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
    hits[0] = [0]
    return MeshSeqSong(
      stepsPerQuarter: 4,
      bpm: 120,
      customBarSteps: customBarSteps,
      pickupSteps: 2,
      swingAmount: 50,
      voices: [
        MeshSeqVoice(
          lowestNote: 60,
          instrument: 0,
          notes: [MeshSeqNote(startStep: 0, lengthSteps: noteLength, pitch: 60)]
        )
      ],
      drums: MeshSeqDrums(bars: 1, patterns: [MeshSeqDrumPattern(hitsBySound: hits)])
    )
  }
}

private enum ReferenceRender {
  static func render(song: MeshSeqSong, sampleRate: Double, seconds: Double, loop: Bool) -> [Float] {
    var stream = MeshSeqSynthStream(
      plan: MeshSeqRenderPlan(song: song),
      sampleRate: sampleRate,
      loop: loop,
      trimGain: 1,
      applySoftClip: false
    )
    let target = Int((seconds * sampleRate).rounded(.up))
    var output: [Float] = []
    output.reserveCapacity(target)
    while output.count < target, !stream.isFinished {
      let frames = min(8192, target - output.count)
      guard let chunk = stream.renderNextChunk(frameCount: frames) else { break }
      output.append(contentsOf: chunk)
    }
    if output.count < target {
      output.append(contentsOf: repeatElement(0, count: target - output.count))
    }
    return output
  }
}

private enum ReferenceBiquad {
  static func steadyGain(
    kind: MeshSeqBiquad.Kind,
    frequency: Double,
    q: Double,
    tone: Double,
    sampleRate: Double
  ) -> Double {
    var filter = MeshSeqBiquad(kind: kind, frequency: frequency, q: q, sampleRate: sampleRate)
    let radians = 2 * Double.pi * tone / sampleRate
    let total = Int(sampleRate.rounded())
    let measured = 4000
    var sum = 0.0
    var inputSum = 0.0
    for index in 0..<total {
      let input = sin(radians * Double(index))
      let output = Double(filter.process(Float(input)))
      if index >= total - measured {
        sum += output * output
        inputSum += input * input
      }
    }
    guard inputSum > 0 else { return ParityLimits.skippedWindowDB }
    return 20 * log10(max(sqrt(sum / inputSum), ParityLimits.amplitudeFloor))
  }
}

private enum ReferenceSpectrum {
  struct Metrics {
    let rmsDB: Double
    let peakDB: Double
    let bands: [Double]
  }

  static func metrics(
    samples: [Float],
    sampleRate: Double,
    fftSize: Int,
    offsetSeconds: Double,
    edges: [Double]
  ) -> Metrics {
    Metrics(
      rmsDB: rmsDB(samples),
      peakDB: peakDB(samples),
      bands: bandFractions(samples: samples, sampleRate: sampleRate, fftSize: fftSize, offsetSeconds: offsetSeconds, edges: edges)
    )
  }

  static func onsetSeconds(samples: [Float], sampleRate: Double, threshold: Double) -> Double? {
    let limit = Float(threshold)
    for (index, sample) in samples.enumerated() where abs(sample) >= limit {
      return Double(index) / sampleRate
    }
    return nil
  }

  static func peakTime(samples: [Float], sampleRate: Double, start: Double, duration: Double) -> Double? {
    let begin = max(0, Int((start * sampleRate).rounded()))
    let end = min(samples.count, begin + max(1, Int((duration * sampleRate).rounded())))
    guard begin < end else { return nil }
    var best = begin
    var bestMagnitude: Float = 0
    for index in begin..<end {
      let magnitude = abs(samples[index])
      if magnitude > bestMagnitude {
        bestMagnitude = magnitude
        best = index
      }
    }
    guard bestMagnitude >= ParityLimits.loopOnsetAmplitude else { return nil }
    return Double(best) / sampleRate
  }

  static func windowRMSDB(samples: [Float], sampleRate: Double, windowSeconds: Double) -> [Double] {
    let width = max(1, Int((windowSeconds * sampleRate).rounded()))
    var windows: [Double] = []
    var start = 0
    while start + width <= samples.count {
      var sum = 0.0
      for sample in samples[start..<(start + width)] {
        let value = Double(sample)
        sum += value * value
      }
      windows.append(20 * log10(max(sqrt(sum / Double(width)), ParityLimits.amplitudeFloor)))
      start += width
    }
    return windows
  }

  private static func rmsDB(_ samples: [Float]) -> Double {
    guard !samples.isEmpty else { return decibels(ParityLimits.amplitudeFloor) }
    var sum = 0.0
    for sample in samples {
      let value = Double(sample)
      sum += value * value
    }
    return decibels(sqrt(sum / Double(samples.count)))
  }

  private static func peakDB(_ samples: [Float]) -> Double {
    var peak = 0.0
    for sample in samples {
      peak = max(peak, abs(Double(sample)))
    }
    return decibels(peak)
  }

  private static func decibels(_ amplitude: Double) -> Double {
    20 * log10(max(amplitude, ParityLimits.amplitudeFloor))
  }

  private static func bandFractions(
    samples: [Float],
    sampleRate: Double,
    fftSize: Int,
    offsetSeconds: Double,
    edges: [Double]
  ) -> [Double] {
    guard fftSize > 1, !samples.isEmpty else { return Array(repeating: 0, count: edges.count + 1) }
    var real = [Double](repeating: 0, count: fftSize)
    var imag = [Double](repeating: 0, count: fftSize)
    let offset = max(0, min(samples.count - 1, Int((offsetSeconds * sampleRate).rounded(.down))))
    for index in 0..<fftSize {
      let sampleIndex = offset + index
      let sample = sampleIndex < samples.count ? Double(samples[sampleIndex]) : 0
      real[index] = sample * hann(index, length: fftSize)
    }
    transform(real: &real, imag: &imag)
    var energy = [Double](repeating: 0, count: edges.count + 1)
    for bin in 1..<(fftSize / 2) {
      let frequency = (Double(bin) * sampleRate) / Double(fftSize)
      let power = real[bin] * real[bin] + imag[bin] * imag[bin]
      var band = edges.count
      for (edgeIndex, edge) in edges.enumerated() where frequency < edge {
        band = edgeIndex
        break
      }
      energy[band] += power
    }
    let total = energy.reduce(0, +)
    guard total > 0 else { return energy }
    return energy.map { $0 / total }
  }

  private static func hann(_ index: Int, length: Int) -> Double {
    0.5 * (1 - cos((2 * Double.pi * Double(index)) / Double(length - 1)))
  }

  private static func transform(real: inout [Double], imag: inout [Double]) {
    let length = real.count
    var index = 1
    var reversed = 0
    while index < length {
      var bit = length >> 1
      while (reversed & bit) != 0 {
        reversed ^= bit
        bit >>= 1
      }
      reversed ^= bit
      if index < reversed {
        real.swapAt(index, reversed)
        imag.swapAt(index, reversed)
      }
      index += 1
    }
    var size = 2
    while size <= length {
      let angle = (-2 * Double.pi) / Double(size)
      let stepReal = cos(angle)
      let stepImag = sin(angle)
      let half = size >> 1
      var start = 0
      while start < length {
        var twiddleReal = 1.0
        var twiddleImag = 0.0
        for offset in 0..<half {
          let evenReal = real[start + offset]
          let evenImag = imag[start + offset]
          let oddIndex = start + offset + half
          let mixedReal = real[oddIndex] * twiddleReal - imag[oddIndex] * twiddleImag
          let mixedImag = real[oddIndex] * twiddleImag + imag[oddIndex] * twiddleReal
          real[oddIndex] = evenReal - mixedReal
          imag[oddIndex] = evenImag - mixedImag
          real[start + offset] = evenReal + mixedReal
          imag[start + offset] = evenImag + mixedImag
          let nextReal = twiddleReal * stepReal - twiddleImag * stepImag
          twiddleImag = twiddleReal * stepImag + twiddleImag * stepReal
          twiddleReal = nextReal
        }
        start += size
      }
      size <<= 1
    }
  }
}

private struct SynthReferenceFile: Decodable {
  let sampleRate: Double
  let noteSeconds: Double
  let captureSeconds: Double
  let fftSize: Int
  let fftOffsetSeconds: Double
  let bandEdgesHz: [Double]
  let onsetThreshold: Double
  let songSampleRate: Double
  let songCaptureSeconds: Double
  let songWindowSeconds: Double
  let midiNote: Int
  let tempoBPM: Int
  let stepsPerQuarter: Int
  let sineCheck: SineCheck
  let instruments: [InstrumentMetric]
  let drums: [DrumMetric]
  let songs: [SongMetric]

  struct SineCheck: Decodable {
    let frequency: Double
    let rmsDB: Double
    let bands: [Double]
  }

  struct InstrumentMetric: Decodable {
    let index: Int
    let noise: Bool
    let rmsDB: Double
    let peakDB: Double
    let bands: [Double]
  }

  struct DrumMetric: Decodable {
    let index: Int
    let rmsDB: Double
    let peakDB: Double
    let bands: [Double]
  }

  struct SongMetric: Decodable {
    let name: String
    let text: String
    let headroom: Double
    let passSeconds: Double
    let onsetSeconds: Double
    let windowRMSDB: [Double]
  }

  static func load() throws -> SynthReferenceFile {
    let url = try #require(Bundle.module.url(
      forResource: "meshseq-synth-reference",
      withExtension: "json",
      subdirectory: "Fixtures"
    ))
    return try JSONDecoder().decode(SynthReferenceFile.self, from: Data(contentsOf: url))
  }
}
