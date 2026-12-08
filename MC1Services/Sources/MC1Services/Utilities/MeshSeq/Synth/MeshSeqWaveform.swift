import Foundation

public enum MeshSeqWaveform: Sendable, Equatable {
  case sine
  case square
  case sawtooth
  case triangle
  case harmonics([Float])
}
