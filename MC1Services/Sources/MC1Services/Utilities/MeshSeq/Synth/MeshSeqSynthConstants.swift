import Foundation

public enum MeshSeqSynthConstants: Sendable {
  public static let defaultSampleRate: Double = 44100
  public static let headroomSampleRate: Double = 16000
  public static let lowpassCeilingHz = 16000.0
  public static let openedLowpassCeilingHz = 18000.0
  public static let lowpassOffsetHz = 300.0
  public static let minimumCutoffHz = 20.0
  public static let maxHeadroomScanSeconds: Double = 30.0
  public static let outputGain: Float = 1.4
  public static let drumLevel: Float = 0.5
  public static let softHitGain: Float = .init(pow(10.0, -10.0 / 20.0))
  public static let headroomCeiling: Float = 0.8
  public static let headroomMargin: Float = 1.12
  public static let softClipThreshold: Float = 0.8
  public static let softClipRange: Float = 0.12
  public static let softClipMaxInput: Float = 2.0
  public static let maxActiveVoices = 48
  public static let maxActiveDrums = 16
  public static let tailFadeSeconds: Double = 0.005
  public static let maxTailExtensionSeconds: Double = 2.0
  public static let minimumFastArpStepSeconds: Double = 0.001
  public static let maxFastArpSteps = 20000
  public static let millisecondsPerSecond: Double = 1000.0
}
