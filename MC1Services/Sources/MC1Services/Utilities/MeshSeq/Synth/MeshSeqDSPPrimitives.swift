import Foundation

enum MeshSeqWaveTableBank {
  static let tableSize = 2048
  private static let webAudioSawPhaseOffset = 0.5

  static let harmonicTables: [Int: [Float]] = {
    var result: [Int: [Float]] = [:]
    let twoPiOverN = 2.0 * Float.pi / Float(tableSize)
    for (index, recipe) in MeshSeqInstrumentTables.recipes.enumerated() {
      guard case let .harmonics(amplitudes) = recipe.waveform else { continue }
      var table = [Float](repeating: 0, count: tableSize + 1)
      var peak: Float = 0
      for sampleIndex in 0..<tableSize {
        let baseAngle = Float(sampleIndex) * twoPiOverN
        var sum: Float = 0
        for (harmonicOffset, amplitude) in amplitudes.enumerated() where amplitude != 0 {
          sum += amplitude * sin(Float(harmonicOffset + 1) * baseAngle)
        }
        table[sampleIndex] = sum
        peak = max(peak, abs(sum))
      }
      if peak > 0 {
        let scale = 1 / peak
        for sampleIndex in 0..<tableSize {
          table[sampleIndex] *= scale
        }
      }
      table[tableSize] = table[0]
      result[index] = table
    }
    return result
  }()

  static func oscillatorSample(
    phase: Double,
    phaseIncrement: Double,
    waveform: MeshSeqWaveform,
    harmonicTable: [Float]?
  ) -> Float {
    switch waveform {
    case .sine:
      return Float(sin(2.0 * .pi * phase))
    case .triangle:
      let t = phase < 0.5 ? (4.0 * phase - 1.0) : (3.0 - 4.0 * phase)
      return Float(t)
    case .sawtooth:
      let shifted = phase + webAudioSawPhaseOffset
      let wrapped = shifted >= 1.0 ? shifted - 1.0 : shifted
      var sample = 2.0 * wrapped - 1.0
      sample -= polyBLEP(phase: wrapped, dt: phaseIncrement)
      return Float(sample)
    case .square:
      var sample = phase < 0.5 ? 1.0 : -1.0
      sample += polyBLEP(phase: phase, dt: phaseIncrement)
      let shifted = phase + 0.5
      let halfPhase = shifted >= 1.0 ? shifted - 1.0 : shifted
      sample -= polyBLEP(phase: halfPhase, dt: phaseIncrement)
      return Float(sample)
    case .harmonics:
      guard let table = harmonicTable else {
        return Float(sin(2.0 * .pi * phase))
      }
      let scaled = phase * Double(tableSize)
      let idx = Int(scaled)
      let frac = Float(scaled - Double(idx))
      let clamped = idx & (tableSize - 1)
      return table[clamped] + (table[clamped + 1] - table[clamped]) * frac
    }
  }

  private static func polyBLEP(phase: Double, dt: Double) -> Double {
    guard dt > 0, dt < 0.5 else { return 0 }
    if phase < dt {
      let x = phase / dt
      return x + x - x * x - 1.0
    }
    if phase > 1.0 - dt {
      let x = (phase - 1.0) / dt
      return x * x + x + x + 1.0
    }
    return 0
  }
}

struct MeshSeqNoiseTable: Sendable {
  let samples: [Float]

  init(sampleRate: Double, deterministic: Bool) {
    let length = max(1, Int((sampleRate * (deterministic ? 2.0 : 1.0)).rounded()))
    var buffer = [Float](repeating: 0, count: length)
    var seed: UInt64 = deterministic ? 12345 : 67891
    for i in 0..<length {
      seed = (seed &* 1_103_515_245 &+ 12345) & 0x7FFF_FFFF
      buffer[i] = Float(Double(seed) / Double(0x3FFF_FFFF) - 1.0)
    }
    self.samples = buffer
  }
}

struct MeshSeqBiquad: Sendable {
  enum Kind: Sendable {
    case lowpass
    case bandpass
    case highpass
  }

  private static let minimumFrequency = 20.0
  private static let nyquistFraction = 0.45
  private static let minimumDecibelQ = -40.0
  private static let maximumDecibelQ = 40.0
  private static let minimumLinearQ = 0.05
  private static let decibelQDivisor = 20.0

  private var b0: Double = 1
  private var b1: Double = 0
  private var b2: Double = 0
  private var a1: Double = 0
  private var a2: Double = 0
  private var x1: Double = 0
  private var x2: Double = 0
  private var y1: Double = 0
  private var y2: Double = 0

  init(kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
    configure(kind: kind, frequency: frequency, q: q, sampleRate: sampleRate)
  }

  mutating func configure(kind: Kind, frequency: Double, q: Double, sampleRate: Double) {
    let minFreq = Self.minimumFrequency
    let maxFreq = max(minFreq, sampleRate * Self.nyquistFraction)
    let clampedFreq = min(max(frequency, minFreq), maxFreq)
    let w0 = 2.0 * .pi * clampedFreq / sampleRate
    let cosW0 = cos(w0)
    let sinW0 = sin(w0)
    let alpha: Double
    switch kind {
    case .lowpass, .highpass:
      let clampedQ = min(max(q, Self.minimumDecibelQ), Self.maximumDecibelQ)
      alpha = sinW0 / (2.0 * pow(10.0, clampedQ / Self.decibelQDivisor))
    case .bandpass:
      alpha = sinW0 / (2.0 * max(q, Self.minimumLinearQ))
    }
    let a0 = 1.0 + alpha

    switch kind {
    case .lowpass:
      b0 = ((1.0 - cosW0) * 0.5) / a0
      b1 = (1.0 - cosW0) / a0
      b2 = b0
    case .highpass:
      b0 = ((1.0 + cosW0) * 0.5) / a0
      b1 = -(1.0 + cosW0) / a0
      b2 = b0
    case .bandpass:
      b0 = alpha / a0
      b1 = 0
      b2 = -alpha / a0
    }
    a1 = (-2.0 * cosW0) / a0
    a2 = (1.0 - alpha) / a0
  }

  mutating func process(_ input: Float) -> Float {
    let x = Double(input)
    let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
    x2 = x1
    x1 = x
    y2 = y1
    y1 = y.isFinite ? y : 0
    return Float(y1)
  }
}

enum MeshSeqAudioCurves {
  static func expTargetCoeff(timeConstant: Double, sampleRate: Double) -> Double {
    guard timeConstant > 0, sampleRate > 0 else { return 1.0 }
    return 1.0 - exp(-1.0 / (timeConstant * sampleRate))
  }

  static func softClip(_ sample: Float) -> Float {
    let clamped = min(max(sample, -MeshSeqSynthConstants.softClipMaxInput), MeshSeqSynthConstants.softClipMaxInput)
    let mag = abs(clamped)
    if mag <= MeshSeqSynthConstants.softClipThreshold {
      return clamped
    }
    let sign: Float = clamped < 0 ? -1 : 1
    let shaped = MeshSeqSynthConstants.softClipThreshold
      + MeshSeqSynthConstants.softClipRange * tanh((mag - MeshSeqSynthConstants.softClipThreshold) / MeshSeqSynthConstants.softClipRange)
    return sign * shaped
  }
}
