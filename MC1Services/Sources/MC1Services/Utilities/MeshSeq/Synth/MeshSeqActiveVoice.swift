import Foundation

struct MeshSeqActiveVoice: Sendable {
  private struct OscLayer: Sendable {
    let ratio: Double
    let normalizedLevel: Float
    let detuneRatio: Double
    var phase: Double
    var fmPhase: Double
  }

  let mixGain: Float
  private let instrumentIndex: Int
  private let recipe: MeshSeqInstrumentRecipe
  private let harmonicTable: [Float]?
  private let baseFreq: Double
  private let sampleRate: Double
  private let endSample: Int
  private let stopSample: Int
  private let attackSamples: Int
  private let peakEnv: Double
  private let sustainEnv: Double
  private let decayCoeff: Double
  private let releaseCoeff: Double

  private var elapsedSamples: Int = 0
  private var envLevel: Double = 0
  private var layers: [OscLayer]
  private var tremPhase: Double = 0
  private var vibPhase: Double = 0
  private var partialPhase: Double = 0
  private var partialEnv: Double = 0
  private let partialCoeff: Double

  private let fastArp: MeshSeqRenderPlan.FastArp?
  private var glideCentsStart: Double = 0
  private let glideSamples: Int
  private var bendCentsCurrent: Double = 0
  private let bendCoeff: Double
  private let fmCoeff: Double
  private var fmDepthRatio: Double = 0

  private var mainFilter: MeshSeqBiquad?
  private var brightFilter: MeshSeqBiquad?
  private var fadeBrightWeight: Double = 1
  private let fadeSweepCoeff: Double
  private var currentSweepCutoff: Double = 0
  private let targetCutoff: Double
  private let sweepCoeff: Double

  private var noiseBurstFilter: MeshSeqBiquad?
  private var noiseBurstEnv: Double = 0
  private let noiseBurstCoeff: Double
  private var noiseBurstCursor: Int
  private var pitchedNoiseCursor: Int
  private var pitchedNoiseAccPhase: Double = 0

  private var echoBuffer: [Float] = []
  private var echoCursor: Int = 0

  private static let reverbFloor = 0.0001
  private static let envFadeTimeConstant = 0.01
  private static let filterSweepUpdateMask = 31
  private static let glideBaseSeconds = 0.072
  private static let glidePerSemitone = 0.008
  private static let maxGlideSeconds = 0.16
  private static let centsPerSemitone = 100.0

  init(
    instrument: Int,
    pitch: Int,
    fromPitch: Int?,
    fastArp: MeshSeqRenderPlan.FastArp? = nil,
    durationSeconds: Double,
    mixGain: Float,
    phaseOffset: Double,
    sampleRate: Double,
    noiseOffset: Int
  ) {
    let clampedInstrument = (0..<MeshSeqInstrumentTables.instrumentCount).contains(instrument)
      ? instrument
      : MeshSeqInstrumentTables.defaultVoiceIndex
    let recipe = MeshSeqInstrumentTables.recipe(for: clampedInstrument)
    self.instrumentIndex = clampedInstrument
    self.recipe = recipe
    if case .harmonics = recipe.waveform {
      self.harmonicTable = MeshSeqWaveTableBank.harmonicTables[clampedInstrument]
    } else {
      self.harmonicTable = nil
    }
    self.baseFreq = 440.0 * pow(2.0, Double(pitch - 69) / 12.0)
    self.mixGain = mixGain * MeshSeqInstrumentTables.level(for: clampedInstrument)
    self.sampleRate = sampleRate
    self.noiseBurstCursor = noiseOffset
    self.pitchedNoiseCursor = noiseOffset

    let duration = max(0.001, durationSeconds)
    let endSec = recipe.isReverse ? duration : max(0.03, duration - min(0.02, duration * 0.1))
    let release = Double(recipe.release)
    let echoTail = recipe.hasEcho ? Double(recipe.echoDelay) * 6.0 : 0.0
    let stopSec = endSec + release * 4.0 + 0.05 + echoTail

    self.endSample = max(1, Int((endSec * sampleRate).rounded()))
    self.stopSample = max(self.endSample + 1, Int((stopSec * sampleRate).rounded()))

    let attack = Double(recipe.attack)
    let decay = Double(recipe.decay)
    self.sustainEnv = Double(recipe.sustain)
    let topSec = min(attack, endSec)
    self.attackSamples = max(0, Int((topSec * sampleRate).rounded()))
    self.peakEnv = attack > 0 ? min(1.0, topSec / attack) : 1.0
    if recipe.isReverse {
      self.envLevel = Self.reverbFloor
    } else if attackSamples == 0 {
      self.envLevel = peakEnv
    }
    self.decayCoeff = MeshSeqAudioCurves.expTargetCoeff(timeConstant: decay / 3.0, sampleRate: sampleRate)
    let relConstant = recipe.isReverse ? Self.envFadeTimeConstant : max(0.0005, release / 3.0)
    self.releaseCoeff = MeshSeqAudioCurves.expTargetCoeff(timeConstant: relConstant, sampleRate: sampleRate)

    let totalWeight = max(1e-6, Float(1.0 + recipe.extraOscillators.reduce(0) { $0 + $1.level }))
    var builtLayers = [OscLayer(
      ratio: 1.0,
      normalizedLevel: 1.0 / totalWeight,
      detuneRatio: 1.0,
      phase: phaseOffset.truncatingRemainder(dividingBy: 1.0),
      fmPhase: phaseOffset.truncatingRemainder(dividingBy: 1.0)
    )]
    for extra in recipe.extraOscillators {
      builtLayers.append(OscLayer(
        ratio: Double(extra.ratio),
        normalizedLevel: extra.level / totalWeight,
        detuneRatio: pow(2.0, Double(extra.detuneCents) / 1200.0),
        phase: phaseOffset.truncatingRemainder(dividingBy: 1.0),
        fmPhase: phaseOffset.truncatingRemainder(dividingBy: 1.0)
      ))
    }
    self.layers = builtLayers
    self.fastArp = fastArp

    if fastArp != nil {
      self.glideCentsStart = 0
      self.glideSamples = 0
      self.bendCentsCurrent = 0
      self.bendCoeff = 0
    } else if let fromPitch, fromPitch != pitch {
      let semis = fromPitch - pitch
      self.glideCentsStart = Double(semis) * Self.centsPerSemitone
      let gTime = min(Self.maxGlideSeconds, Self.glideBaseSeconds + Self.glidePerSemitone * Double(abs(semis)), duration * 0.5)
      self.glideSamples = max(1, Int((gTime * sampleRate).rounded()))
      self.bendCoeff = 0
    } else {
      self.glideCentsStart = 0
      self.glideSamples = 0
      self.bendCentsCurrent = recipe.hasBend ? Double(recipe.bendSemitones) * Self.centsPerSemitone : 0
      self.bendCoeff = recipe.hasBend
        ? MeshSeqAudioCurves.expTargetCoeff(timeConstant: Double(recipe.bendTime) / 3.0, sampleRate: sampleRate)
        : 0
    }

    self.fmCoeff = recipe.hasFM
      ? MeshSeqAudioCurves.expTargetCoeff(timeConstant: Double(recipe.fmDecay) / 3.0, sampleRate: sampleRate)
      : 0
    self.fmDepthRatio = Double(recipe.fmIndex)

    self.partialEnv = recipe.hasPercussivePartial ? Double(recipe.partialLevel) : 0
    self.partialCoeff = recipe.hasPercussivePartial
      ? MeshSeqAudioCurves.expTargetCoeff(timeConstant: Double(recipe.partialDecay) / 3.0, sampleRate: sampleRate)
      : 0

    let lowpassOffset = recipe.isBandpass ? 0.0 : MeshSeqSynthConstants.lowpassOffsetHz
    let cut = min(
      MeshSeqSynthConstants.lowpassCeilingHz,
      baseFreq * Double(recipe.lowpassMultiplier) + lowpassOffset
    )
    self.targetCutoff = cut
    self.fadeSweepCoeff = MeshSeqAudioCurves.expTargetCoeff(timeConstant: Double(recipe.filterEnvTime) / 3.0, sampleRate: sampleRate)
    self.sweepCoeff = fadeSweepCoeff

    if recipe.lowpassMultiplier > 0 {
      let kind: MeshSeqBiquad.Kind = recipe.isBandpass ? .bandpass : .lowpass
      let q = Double(recipe.resonance ?? (recipe.isBandpass ? 1.0 : 0.7))
      let opened = cut * (1.0 + Double(recipe.filterEnvAmount))
      let brightCut = min(
        MeshSeqSynthConstants.openedLowpassCeilingHz,
        max(MeshSeqSynthConstants.minimumCutoffHz, opened)
      )
      if recipe.filterEnvAmount != 0, recipe.usesFadeSweep {
        self.brightFilter = MeshSeqBiquad(kind: kind, frequency: brightCut, q: q, sampleRate: sampleRate)
        self.mainFilter = MeshSeqBiquad(kind: kind, frequency: cut, q: q, sampleRate: sampleRate)
      } else if recipe.filterEnvAmount != 0 {
        self.currentSweepCutoff = brightCut
        self.mainFilter = MeshSeqBiquad(kind: kind, frequency: brightCut, q: q, sampleRate: sampleRate)
      } else {
        self.mainFilter = MeshSeqBiquad(kind: kind, frequency: cut, q: q, sampleRate: sampleRate)
      }
    }

    if recipe.hasNoiseBurst {
      let nzFreq = min(15000.0, baseFreq * Double(recipe.noiseFilterMultiplier))
      self.noiseBurstFilter = MeshSeqBiquad(kind: .bandpass, frequency: nzFreq, q: 0.8, sampleRate: sampleRate)
      self.noiseBurstEnv = Double(recipe.noiseLevel)
      self.noiseBurstCoeff = MeshSeqAudioCurves.expTargetCoeff(timeConstant: Double(recipe.noiseDecay) / 3.0, sampleRate: sampleRate)
    } else {
      self.noiseBurstCoeff = 0
    }

    if recipe.hasEcho {
      let delaySamples = max(1, Int((Double(recipe.echoDelay) * sampleRate).rounded()))
      self.echoBuffer = [Float](repeating: 0, count: delaySamples)
    }
  }

  var isFinished: Bool {
    elapsedSamples >= stopSample
  }

  var currentActivityEstimate: Float {
    Float(envLevel) * mixGain
  }

  mutating func nextSample(noise: [Float]) -> Float {
    guard !isFinished else { return 0 }
    let idx = elapsedSamples
    elapsedSamples += 1

    let pitchRatio = computePitchRatio(atSample: idx)
    var signal = synthesizeSource(pitchRatio: pitchRatio, noise: noise)

    if noiseBurstEnv > 1e-6, let filteredNoise = noiseBurstFilter?.process({
      if noise.isEmpty { return 0 }
      let sample = noise[noiseBurstCursor % noise.count]
      noiseBurstCursor += 1
      return sample
    }()) {
      signal += filteredNoise * Float(noiseBurstEnv)
      let target = idx < endSample ? Double(recipe.noiseLevel) * 0.35 : 0.0
      let coeff = idx < endSample ? noiseBurstCoeff : releaseCoeff
      noiseBurstEnv += (target - noiseBurstEnv) * coeff
    }

    if let brightOut = brightFilter?.process(signal), let darkOut = mainFilter?.process(signal) {
      let bw = Float(fadeBrightWeight)
      signal = brightOut * bw + darkOut * (1.0 - bw)
      fadeBrightWeight += (0.0 - fadeBrightWeight) * fadeSweepCoeff
    } else if mainFilter != nil {
      if recipe.filterEnvAmount != 0 {
        currentSweepCutoff += (targetCutoff - currentSweepCutoff) * sweepCoeff
        if (idx & Self.filterSweepUpdateMask) == 0 {
          let kind: MeshSeqBiquad.Kind = recipe.isBandpass ? .bandpass : .lowpass
          let q = Double(recipe.resonance ?? (recipe.isBandpass ? 1.0 : 0.7))
          mainFilter?.configure(kind: kind, frequency: currentSweepCutoff, q: q, sampleRate: sampleRate)
        }
      }
      signal = mainFilter?.process(signal) ?? signal
    }

    if recipe.drive > 0 {
      let norm = tanh(recipe.drive)
      if norm > 1e-6 {
        signal = tanh(recipe.drive * signal) / norm
      }
    }

    if recipe.hasTremolo {
      tremPhase = (tremPhase + Double(recipe.tremoloRateHz) / sampleRate).truncatingRemainder(dividingBy: 1.0)
      let lfo = Float(sin(2.0 * .pi * tremPhase))
      let halfDepth = recipe.tremoloDepth * 0.5
      signal *= (1.0 - halfDepth) + halfDepth * lfo
    }

    let amp = advanceEnvelope(atSample: idx)
    var outSample = signal * Float(amp) * mixGain

    if !echoBuffer.isEmpty {
      let delayed = echoBuffer[echoCursor]
      let wet = delayed * recipe.echoFeedback
      outSample += wet
      echoBuffer[echoCursor] = outSample
      echoCursor = (echoCursor + 1) % echoBuffer.count
    }

    return outSample
  }

  private mutating func computePitchRatio(atSample idx: Int) -> Double {
    var cents = 0.0
    if let fastArp, !fastArp.semitoneOffsets.isEmpty {
      let elapsedSeconds = Double(idx) / sampleRate
      let rawStep = Int(floor(elapsedSeconds / fastArp.stepSeconds))
      let stepIndex = min(MeshSeqSynthConstants.maxFastArpSteps - 1, max(0, rawStep))
      let semitones = fastArp.semitoneOffsets[stepIndex % fastArp.semitoneOffsets.count]
      cents += Double(semitones) * Self.centsPerSemitone
    } else if glideSamples > 0 {
      if idx < glideSamples {
        cents += glideCentsStart * (1.0 - Double(idx) / Double(glideSamples))
      }
    } else if bendCentsCurrent != 0 {
      cents += bendCentsCurrent
      bendCentsCurrent += (0.0 - bendCentsCurrent) * bendCoeff
    }

    if recipe.hasVibrato {
      vibPhase = (vibPhase + Double(recipe.vibratoRateHz) / sampleRate).truncatingRemainder(dividingBy: 1.0)
      let t = Double(idx) / sampleRate
      let rampDuration = Double(recipe.vibratoDelay) + 0.05
      let depthFactor = t < rampDuration ? (t / max(rampDuration, 0.001)) : 1.0
      cents += sin(2.0 * .pi * vibPhase) * Double(recipe.vibratoDepthCents) * depthFactor
    }

    return cents == 0 ? 1.0 : pow(2.0, cents / 1200.0)
  }

  private mutating func synthesizeSource(pitchRatio: Double, noise: [Float]) -> Float {
    if recipe.isPitchedNoise {
      guard !noise.isEmpty else { return 0 }
      let count = noise.count
      let intIdx = Int(pitchedNoiseAccPhase) % count
      let frac = Float(pitchedNoiseAccPhase - floor(pitchedNoiseAccPhase))
      let s0 = noise[intIdx]
      let s1 = noise[(intIdx + 1) % count]
      pitchedNoiseAccPhase += pitchRatio
      return s0 + (s1 - s0) * frac
    }

    var sum: Float = 0
    for i in layers.indices {
      let layerFreq = baseFreq * layers[i].ratio * layers[i].detuneRatio * pitchRatio
      var instFreq = layerFreq
      if recipe.hasFM {
        let modFreq = baseFreq * layers[i].ratio * Double(recipe.fmRatio)
        layers[i].fmPhase = wrappedPhase(layers[i].fmPhase + modFreq / sampleRate)
        instFreq += layerFreq * fmDepthRatio * sin(2.0 * .pi * layers[i].fmPhase)
      }
      let dt = instFreq / sampleRate
      layers[i].phase = wrappedPhase(layers[i].phase + dt)
      sum += MeshSeqWaveTableBank.oscillatorSample(
        phase: layers[i].phase,
        phaseIncrement: abs(dt),
        waveform: recipe.waveform,
        harmonicTable: harmonicTable
      ) * layers[i].normalizedLevel
    }

    if recipe.hasFM {
      let fmTarget = Double(recipe.fmIndex) * 0.15
      fmDepthRatio += (fmTarget - fmDepthRatio) * fmCoeff
    }

    if recipe.hasPercussivePartial, partialEnv > 1e-6 {
      let pFreq = baseFreq * Double(recipe.partialRatio)
      partialPhase = (partialPhase + pFreq / sampleRate).truncatingRemainder(dividingBy: 1.0)
      sum += Float(sin(2.0 * .pi * partialPhase) * partialEnv)
      partialEnv += (0.0 - partialEnv) * partialCoeff
    }

    return sum
  }

  private func wrappedPhase(_ phase: Double) -> Double {
    var wrapped = phase.truncatingRemainder(dividingBy: 1.0)
    if wrapped < 0 { wrapped += 1 }
    return wrapped
  }

  private mutating func advanceEnvelope(atSample idx: Int) -> Double {
    let current = envLevel
    if recipe.isReverse {
      if idx < endSample {
        let ratio = Double(idx + 1) / Double(endSample)
        envLevel = pow(Self.reverbFloor, 1.0 - ratio)
      } else {
        envLevel += (0.0 - envLevel) * releaseCoeff
      }
      return current
    }

    if idx >= endSample {
      envLevel += (0.0 - envLevel) * releaseCoeff
    } else if idx < attackSamples {
      envLevel = peakEnv * Double(idx + 1) / Double(attackSamples)
    } else if sustainEnv < 1.0 {
      envLevel += (sustainEnv - envLevel) * decayCoeff
    }
    return current
  }

  private mutating func readNoise(_ noise: [Float], cursor: inout Int) -> Float {
    guard !noise.isEmpty else { return 0 }
    let idx = cursor % noise.count
    cursor += 1
    return noise[idx]
  }
}
