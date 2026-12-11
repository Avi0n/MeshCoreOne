import Foundation

struct MeshSeqAWeightFilter: Sendable {
  static func amplitudeGain(frequencyHz: Double) -> Double {
    guard frequencyHz > 0, frequencyHz.isFinite else { return 0 }
    let frequencySquared = frequencyHz * frequencyHz
    let highSquared = Pole.highHz * Pole.highHz
    let numerator = highSquared * frequencySquared * frequencySquared
    let denominator = (frequencySquared + Pole.lowHz * Pole.lowHz)
      * sqrt((frequencySquared + Pole.midLowHz * Pole.midLowHz)
        * (frequencySquared + Pole.midHighHz * Pole.midHighHz))
      * (frequencySquared + highSquared)
    guard denominator > 0, numerator > 0 else { return 0 }
    let decibels = 20.0 * log10(numerator / denominator) + Pole.offsetDB
    return pow(10.0, decibels / 20.0)
  }

  static func calibrated(sampleRate: Double) -> MeshSeqAWeightFilter {
    var probe = MeshSeqAWeightFilter(sampleRate: sampleRate, gain: 1)
    let count = max(2, Int((Calibration.durationSeconds * sampleRate).rounded()))
    let angularStep = 2.0 * Double.pi * Calibration.frequencyHz / sampleRate
    var sumSquares = 0.0
    let measureStart = count / 2
    for index in 0..<count {
      let output = probe.process(sin(angularStep * Double(index)))
      if index >= measureStart {
        sumSquares += output * output
      }
    }
    let measuredCount = count - measureStart
    let measuredRMS = measuredCount > 0 ? sqrt(sumSquares / Double(measuredCount)) : 0
    let targetRMS = amplitudeGain(frequencyHz: Calibration.frequencyHz) / sqrt(2.0)
    let gain = measuredRMS > 0 ? targetRMS / measuredRMS : 0
    return MeshSeqAWeightFilter(sampleRate: sampleRate, gain: gain)
  }

  mutating func process(_ sample: Double) -> Double {
    let first = stageA.process(sample)
    let second = stageB.process(first)
    return gain * stageC.process(second)
  }

  private struct Section {
    var b0: Double
    var b1: Double
    var b2: Double
    var a1: Double
    var a2: Double
    var x1 = 0.0
    var x2 = 0.0
    var y1 = 0.0
    var y2 = 0.0

    mutating func process(_ sample: Double) -> Double {
      let output = b0 * sample + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
      x2 = x1
      x1 = sample
      y2 = y1
      y1 = output
      return output
    }
  }

  private enum Pole {
    static let lowHz = 20.598997
    static let midLowHz = 107.65265
    static let midHighHz = 737.86223
    static let highHz = 12194.217
    static let offsetDB = 2.0
  }

  private enum Calibration {
    static let frequencyHz = 1000.0
    static let durationSeconds = 0.1
  }

  private var stageA: Section
  private var stageB: Section
  private var stageC: Section
  private let gain: Double

  private init(sampleRate: Double, gain: Double) {
    let bilinearK = 2.0 * sampleRate
    let poleLow = 2.0 * Double.pi * Pole.lowHz
    let poleMidLow = 2.0 * Double.pi * Pole.midLowHz
    let poleMidHigh = 2.0 * Double.pi * Pole.midHighHz
    let poleHigh = 2.0 * Double.pi * Pole.highHz
    stageA = Self.section(
      n2: 1, n1: 0, n0: 0,
      d2: 1, d1: 2 * poleLow, d0: poleLow * poleLow,
      bilinearK: bilinearK
    )
    stageB = Self.section(
      n2: 1, n1: 0, n0: 0,
      d2: 1, d1: poleMidLow + poleHigh, d0: poleMidLow * poleHigh,
      bilinearK: bilinearK
    )
    stageC = Self.section(
      n2: 0, n1: 0, n0: 1,
      d2: 1, d1: poleMidHigh + poleHigh, d0: poleMidHigh * poleHigh,
      bilinearK: bilinearK
    )
    self.gain = gain
  }

  private static func section(
    n2: Double,
    n1: Double,
    n0: Double,
    d2: Double,
    d1: Double,
    d0: Double,
    bilinearK: Double
  ) -> Section {
    let kSquared = bilinearK * bilinearK
    let numerator0 = n2 * kSquared + n1 * bilinearK + n0
    let numerator1 = -2.0 * n2 * kSquared + 2.0 * n0
    let numerator2 = n2 * kSquared - n1 * bilinearK + n0
    let denominator0 = d2 * kSquared + d1 * bilinearK + d0
    let denominator1 = -2.0 * d2 * kSquared + 2.0 * d0
    let denominator2 = d2 * kSquared - d1 * bilinearK + d0
    let scale = denominator0 == 0 ? 0 : 1.0 / denominator0
    return Section(
      b0: numerator0 * scale,
      b1: numerator1 * scale,
      b2: numerator2 * scale,
      a1: denominator1 * scale,
      a2: denominator2 * scale
    )
  }
}
