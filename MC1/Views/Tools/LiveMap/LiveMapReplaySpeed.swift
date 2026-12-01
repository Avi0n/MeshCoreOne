import Foundation

/// Replay playback rates. Travel scales with the rate; pulses keep their duration.
enum LiveMapReplaySpeed: Double, CaseIterable {
  case normal = 1
  case double = 2
  case quadruple = 4
  case octuple = 8
}
