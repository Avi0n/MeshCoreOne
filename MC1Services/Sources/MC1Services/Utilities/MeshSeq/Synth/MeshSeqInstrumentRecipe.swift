import Foundation

public struct MeshSeqInstrumentRecipe: Sendable, Equatable {
  public let waveform: MeshSeqWaveform
  public let extraOscillators: [MeshSeqExtraOscillator]
  public let attack: Float
  public let decay: Float
  public let sustain: Float
  public let release: Float
  public let lowpassMultiplier: Float
  public let isBandpass: Bool
  public let resonance: Float?
  public let filterEnvAmount: Float
  public let filterEnvTime: Float
  public let vibratoRateHz: Float
  public let vibratoDepthCents: Float
  public let vibratoDelay: Float
  public let tremoloRateHz: Float
  public let tremoloDepth: Float
  public let bendSemitones: Float
  public let bendTime: Float
  public let noiseLevel: Float
  public let noiseDecay: Float
  public let noiseFilterMultiplier: Float
  public let fmRatio: Float
  public let fmIndex: Float
  public let fmDecay: Float
  public let partialRatio: Float
  public let partialLevel: Float
  public let partialDecay: Float
  public let drive: Float
  public let echoDelay: Float
  public let echoFeedback: Float
  public let isReverse: Bool
  public let isPitchedNoise: Bool

  public init(
    waveform: MeshSeqWaveform = .sawtooth,
    extraOscillators: [MeshSeqExtraOscillator] = [],
    attack: Float = 0.005,
    decay: Float = 0.3,
    sustain: Float = 0.8,
    release: Float = 0.1,
    lowpassMultiplier: Float = 0,
    isBandpass: Bool = false,
    resonance: Float? = nil,
    filterEnvAmount: Float = 0,
    filterEnvTime: Float = 0.2,
    vibratoRateHz: Float = 0,
    vibratoDepthCents: Float = 0,
    vibratoDelay: Float = 0,
    tremoloRateHz: Float = 0,
    tremoloDepth: Float = 0,
    bendSemitones: Float = 0,
    bendTime: Float = 0,
    noiseLevel: Float = 0,
    noiseDecay: Float = 0,
    noiseFilterMultiplier: Float = 0,
    fmRatio: Float = 0,
    fmIndex: Float = 0,
    fmDecay: Float = 0,
    partialRatio: Float = 0,
    partialLevel: Float = 0,
    partialDecay: Float = 0,
    drive: Float = 0,
    echoDelay: Float = 0,
    echoFeedback: Float = 0,
    isReverse: Bool = false,
    isPitchedNoise: Bool = false
  ) {
    self.waveform = waveform
    self.extraOscillators = extraOscillators
    self.attack = attack
    self.decay = decay
    self.sustain = sustain
    self.release = release
    self.lowpassMultiplier = lowpassMultiplier
    self.isBandpass = isBandpass
    self.resonance = resonance
    self.filterEnvAmount = filterEnvAmount
    self.filterEnvTime = filterEnvTime
    self.vibratoRateHz = vibratoRateHz
    self.vibratoDepthCents = vibratoDepthCents
    self.vibratoDelay = vibratoDelay
    self.tremoloRateHz = tremoloRateHz
    self.tremoloDepth = tremoloDepth
    self.bendSemitones = bendSemitones
    self.bendTime = bendTime
    self.noiseLevel = noiseLevel
    self.noiseDecay = noiseDecay
    self.noiseFilterMultiplier = noiseFilterMultiplier
    self.fmRatio = fmRatio
    self.fmIndex = fmIndex
    self.fmDecay = fmDecay
    self.partialRatio = partialRatio
    self.partialLevel = partialLevel
    self.partialDecay = partialDecay
    self.drive = drive
    self.echoDelay = echoDelay
    self.echoFeedback = echoFeedback
    self.isReverse = isReverse
    self.isPitchedNoise = isPitchedNoise
  }

  public var usesFadeSweep: Bool {
    let effectiveQ = resonance ?? (isBandpass ? 1.0 : 0.7)
    return filterEnvTime < 0.4 && effectiveQ <= 1.0 && filterEnvAmount > 0
  }

  public var hasVibrato: Bool {
    vibratoRateHz > 0 && vibratoDepthCents != 0
  }

  public var hasTremolo: Bool {
    tremoloRateHz > 0 && tremoloDepth > 0
  }

  public var hasBend: Bool {
    bendSemitones != 0 && bendTime > 0
  }

  public var hasNoiseBurst: Bool {
    noiseLevel > 0
  }

  public var hasFM: Bool {
    fmRatio > 0 && fmIndex > 0
  }

  public var hasPercussivePartial: Bool {
    partialRatio > 0 && partialLevel > 0
  }

  public var hasEcho: Bool {
    echoDelay > 0 && echoFeedback > 0
  }
}
