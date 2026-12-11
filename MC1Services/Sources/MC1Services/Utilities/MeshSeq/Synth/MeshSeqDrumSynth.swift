import Foundation

struct MeshSeqActiveDrum: Sendable {
  let sound: Int
  let gain: Float
  private(set) var elapsedSamples: Int = 0
  let totalSamples: Int

  private var phaseA: Double = 0
  private var phaseB: Double = 0
  private var noiseCursor: Int
  private var filter: MeshSeqBiquad?
  private let sampleRate: Double

  private static let envFloor = 0.0001
  private static let defaultStopPadding = 0.05
  private static let defaultWebAudioHighpassQ = 1.0

  init(sound: Int, gain: Float, sampleRate: Double, noiseOffset: Int) {
    self.sound = sound
    self.gain = gain
    self.sampleRate = sampleRate
    self.noiseCursor = noiseOffset

    let bodyDuration: Double
    switch sound {
    case 0:
      bodyDuration = 0.31
      self.filter = nil
    case 1:
      bodyDuration = 0.17
      self.filter = MeshSeqBiquad(kind: .highpass, frequency: 1200, q: Self.defaultWebAudioHighpassQ, sampleRate: sampleRate)
    case 2:
      bodyDuration = 0.045
      self.filter = MeshSeqBiquad(kind: .highpass, frequency: 7000, q: Self.defaultWebAudioHighpassQ, sampleRate: sampleRate)
    case 3:
      bodyDuration = 0.3
      self.filter = MeshSeqBiquad(kind: .highpass, frequency: 7000, q: Self.defaultWebAudioHighpassQ, sampleRate: sampleRate)
    case 4:
      bodyDuration = 0.21
      self.filter = MeshSeqBiquad(kind: .bandpass, frequency: 1400, q: 1.2, sampleRate: sampleRate)
    case 5:
      bodyDuration = 0.08
      self.filter = MeshSeqBiquad(kind: .bandpass, frequency: 392 * 1.5, q: 1.4, sampleRate: sampleRate)
    case 6:
      bodyDuration = 0.08
      self.filter = MeshSeqBiquad(kind: .bandpass, frequency: 587 * 1.5, q: 1.4, sampleRate: sampleRate)
    default:
      bodyDuration = 1.1
      self.filter = MeshSeqBiquad(kind: .highpass, frequency: 4500, q: Self.defaultWebAudioHighpassQ, sampleRate: sampleRate)
    }

    self.totalSamples = max(1, Int(((bodyDuration + Self.defaultStopPadding) * sampleRate).rounded()))
  }

  var isFinished: Bool {
    elapsedSamples >= totalSamples
  }

  var currentActivityEstimate: Float {
    let progress = Double(elapsedSamples) / Double(totalSamples)
    return gain * Float(max(0, 1.0 - progress))
  }

  mutating func nextSample(noise: [Float]) -> Float {
    guard !isFinished else { return 0 }
    let t = Double(elapsedSamples) / sampleRate
    elapsedSamples += 1

    let raw: Double = switch sound {
    case 0:
      renderKick(at: t)
    case 1:
      renderSnare(at: t, noise: nextNoiseSample(noise))
    case 2:
      renderHat(at: t, decay: 0.045, noise: nextNoiseSample(noise))
    case 3:
      renderHat(at: t, decay: 0.3, noise: nextNoiseSample(noise))
    case 4:
      renderClap(at: t, noise: nextNoiseSample(noise))
    case 5:
      renderBlock(at: t, baseFreq: 392)
    case 6:
      renderBlock(at: t, baseFreq: 587)
    default:
      renderCrash(at: t, noise: nextNoiseSample(noise))
    }

    return Float(raw) * gain
  }

  private mutating func nextNoiseSample(_ noise: [Float]) -> Float {
    guard !noise.isEmpty else { return 0 }
    let idx = noiseCursor % noise.count
    noiseCursor += 1
    return noise[idx]
  }

  private mutating func renderKick(at t: Double) -> Double {
    let freq = Self.expRamp(from: 150, to: 45, time: t, duration: 0.12)
    phaseA = (phaseA + freq / sampleRate).truncatingRemainder(dividingBy: 1.0)
    let osc = sin(2.0 * .pi * phaseA)
    return osc * Self.attackDecayEnvelope(time: t, attack: 0.001, peak: 0.9, decay: 0.3)
  }

  private mutating func renderSnare(at t: Double, noise: Float) -> Double {
    let filtered = Double(filter?.process(noise) ?? noise)
    let noisePart = filtered * Self.attackDecayEnvelope(time: t, attack: 0.001, peak: 0.42, decay: 0.16)

    let toneFreq = Self.expRamp(from: 220, to: 160, time: t, duration: 0.05)
    phaseA = (phaseA + toneFreq / sampleRate).truncatingRemainder(dividingBy: 1.0)
    let tri = phaseA < 0.5 ? (4.0 * phaseA - 1.0) : (3.0 - 4.0 * phaseA)
    let tonePart = tri * Self.attackDecayEnvelope(time: t, attack: 0.001, peak: 0.32, decay: 0.07)
    return noisePart + tonePart
  }

  private mutating func renderHat(at t: Double, decay: Double, noise: Float) -> Double {
    let filtered = Double(filter?.process(noise) ?? noise)
    return filtered * Self.attackDecayEnvelope(time: t, attack: 0.001, peak: 0.26, decay: decay)
  }

  private mutating func renderClap(at t: Double, noise: Float) -> Double {
    let filtered = Double(filter?.process(noise) ?? noise)
    let env: Double = if t < 0.011 {
      Self.expRamp(from: 0.5, to: 0.06, time: t, duration: 0.009)
    } else if t < 0.022 {
      Self.expRamp(from: 0.5, to: 0.06, time: t - 0.011, duration: 0.009)
    } else if t < 0.031 {
      Self.expRamp(from: 0.5, to: 0.06, time: t - 0.022, duration: 0.009)
    } else if t < 0.2 {
      Self.expRamp(from: 0.4, to: Self.envFloor, time: t - 0.031, duration: 0.2 - 0.031)
    } else {
      0
    }
    return filtered * env
  }

  private mutating func renderBlock(at t: Double, baseFreq: Double) -> Double {
    let freq = Self.expRamp(from: baseFreq * 1.06, to: baseFreq, time: t, duration: 0.012)
    let dt = freq / sampleRate
    phaseA = (phaseA + dt).truncatingRemainder(dividingBy: 1.0)
    let sq = Float(MeshSeqWaveTableBank.oscillatorSample(phase: phaseA, phaseIncrement: dt, waveform: .square, harmonicTable: nil))
    let filtered = Double(filter?.process(sq) ?? sq)
    return filtered * Self.attackDecayEnvelope(time: t, attack: 0.001, peak: 0.55, decay: 0.07)
  }

  private mutating func renderCrash(at t: Double, noise: Float) -> Double {
    let filtered = Double(filter?.process(noise) ?? noise)
    return filtered * Self.attackDecayEnvelope(time: t, attack: 0.003, peak: 0.28, decay: 1.1)
  }

  private static func attackDecayEnvelope(time: Double, attack: Double, peak: Double, decay: Double) -> Double {
    if time < attack {
      return expRamp(from: envFloor, to: peak, time: time, duration: attack)
    }
    let decayTime = time - attack
    if decayTime >= decay {
      return 0
    }
    return expRamp(from: peak, to: envFloor, time: decayTime, duration: decay)
  }

  private static func expRamp(from start: Double, to end: Double, time: Double, duration: Double) -> Double {
    guard duration > 0 else { return end }
    let ratio = min(max(time / duration, 0), 1)
    return start * pow(end / start, ratio)
  }
}
