import Foundation

enum TimelineJumpOutcome: Sendable, Equatable {
  case loaded
  case messageNotFound
  case cancelled
  case failed
}
