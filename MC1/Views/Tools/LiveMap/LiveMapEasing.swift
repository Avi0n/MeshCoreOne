import Foundation

/// The streak's single ease-in-out curve, a CSS-style cubic Bézier from (0, 0) to (1, 1).
struct LiveMapEasing: Equatable {
  let x1: Double
  let y1: Double
  let x2: Double
  let y2: Double

  /// `cubic-bezier(.45, 0, .25, 1)`, the approved streak motion.
  static let streak = LiveMapEasing(x1: 0.45, y1: 0, x2: 0.25, y2: 1)

  private static let solverIterations = 40

  /// Route progress for a time fraction.
  func progress(atTime time: Double) -> Double {
    let parameter = Self.solve(clamp(time)) { bezier(x1, x2, $0) }
    return bezier(y1, y2, parameter)
  }

  /// Time fraction at which the curve reaches a route progress.
  func time(atProgress progress: Double) -> Double {
    let parameter = Self.solve(clamp(progress)) { bezier(y1, y2, $0) }
    return bezier(x1, x2, parameter)
  }

  private func bezier(_ first: Double, _ second: Double, _ parameter: Double) -> Double {
    let inverse = 1 - parameter
    return 3 * inverse * inverse * parameter * first
      + 3 * inverse * parameter * parameter * second
      + parameter * parameter * parameter
  }

  private func clamp(_ value: Double) -> Double {
    min(1, max(0, value))
  }

  /// Bisection: every component is monotonic on [0, 1] for this curve's control points.
  private static func solve(_ target: Double, _ function: (Double) -> Double) -> Double {
    var low = 0.0
    var high = 1.0
    for _ in 0..<solverIterations {
      let middle = (low + high) / 2
      if function(middle) < target {
        low = middle
      } else {
        high = middle
      }
    }
    return (low + high) / 2
  }
}
