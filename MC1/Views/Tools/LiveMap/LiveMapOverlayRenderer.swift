import CoreLocation
import MC1Services
import SwiftUI

/// Draws one overlay frame. Every shape is a function of the scheduler and the frame date.
@MainActor
struct LiveMapOverlayRenderer {
  enum Metrics {
    static let trailOpacity: Double = 0.35
    static let dimmedTrailOpacity: Double = 0.1
    static let trailWidth: CGFloat = 2
    static let dash: [CGFloat] = [4, 4]
    static let streakWidth: CGFloat = 3.5
    static let glowWidth: CGFloat = 9
    static let glowBlur: CGFloat = 5
    static let glowOpacity: Double = 0.6
    /// How far behind the head the tail runs, as a fraction of travel time.
    static let tailLag: Double = 0.14
    static let pinRadius: CGFloat = 6
    static let hairline: CGFloat = 1

    // Center fill: a spring to 1.45, settled by 0.55 s, faded by 1.4 s.
    static let fillPeakScale: CGFloat = 1.45
    static let fillRise: TimeInterval = 0.2
    static let fillSettle: TimeInterval = 0.55
    static let fillFade: TimeInterval = 1.4
    static let uncertainFillOpacity: Double = 0.5
    /// Half-cycles of the settle: past 1 the fill undershoots once before resting.
    static let springHalfCycles: Double = 1.5

    // Halo: 0.6 to 2.4, peak opacity 0.3, gone by 0.8 s.
    static let haloStartScale: CGFloat = 0.6
    static let haloEndScale: CGFloat = 2.4
    static let haloPeakOpacity: Double = 0.3
    static let haloDuration: TimeInterval = 0.8
    /// Fraction of the halo's life at which it peaks.
    static let haloPeakProgress: Double = 0.2

    // Rings: 0.7 to 3.6 over 1.1 s, the second 0.14 s later at half opacity.
    static let ringStartScale: CGFloat = 0.7
    static let ringEndScale: CGFloat = 3.6
    static let ringDuration: TimeInterval = 1.1
    static let secondRingDelay: TimeInterval = 0.14
    static let secondRingOpacity: Double = 0.5
    static let uncertainRingOpacity: Double = 0.45

    /// Reduce Motion: each hop's fill and each trail fade in over this.
    static let reducedFade: TimeInterval = 0.35
  }

  let projector: LiveMapProjector
  let projectionVersion: Int
  let trailCache: LiveMapTrailPathCache
  let reduceMotion: Bool
  let highlighted: Set<LiveMapAnimationScheduler.RouteSignature>
  let hiddenTypes: Set<PayloadType>

  func draw(scheduler: LiveMapAnimationScheduler, in context: inout GraphicsContext, size: CGSize, at now: Date) {
    let animations = scheduler.activeAnimations(at: now).filter { !hiddenTypes.contains($0.payloadType) }
    drawTrails(scheduler.trails(at: now), animations: animations, in: &context, at: now)
    for animation in animations {
      let color = LiveMapPacketStyle(animation.payloadType).color
      if !reduceMotion {
        drawStreak(animation, color: color, in: &context, at: now)
      }
      for crossing in animation.crossings where crossing.time <= now {
        guard let center = projector.point(for: crossing.coordinate) else { continue }
        drawPulse(crossing, at: center, color: color, in: &context, now: now)
      }
    }
  }

  // MARK: - Trails

  private func drawTrails(
    _ trails: [LiveMapAnimationScheduler.Trail],
    animations: [LiveMapAnimationScheduler.Animation],
    in context: inout GraphicsContext,
    at now: Date
  ) {
    let starts = Dictionary(animations.map { ($0.id.route, $0.start) }, uniquingKeysWith: max)
    for trail in trails where !hiddenTypes.contains(trail.payloadType) {
      let signature = LiveMapAnimationScheduler.RouteSignature(trail.route)
      var opacity = trail.opacity(at: now)
      opacity *= highlighted.isEmpty || highlighted.contains(signature)
        ? Metrics.trailOpacity
        : Metrics.dimmedTrailOpacity
      if reduceMotion, let start = starts[signature] {
        opacity *= min(1, now.timeIntervalSince(start) / Metrics.reducedFade)
      }
      let paths = trailCache.paths(for: trail, version: projectionVersion, project: projector.point(for:))
      let shading = GraphicsContext.Shading.color(LiveMapPacketStyle(trail.payloadType).color.opacity(opacity))
      context.stroke(paths.solid, with: shading, style: StrokeStyle(lineWidth: Metrics.trailWidth, lineCap: .round))
      context.stroke(
        paths.dashed,
        with: shading,
        style: StrokeStyle(lineWidth: Metrics.trailWidth, lineCap: .round, dash: Metrics.dash)
      )
    }
  }

  // MARK: - Streak

  private func drawStreak(
    _ animation: LiveMapAnimationScheduler.Animation,
    color: Color,
    in context: inout GraphicsContext,
    at now: Date
  ) {
    guard animation.travelDuration > 0, animation.waypoints.count > 1 else { return }
    let elapsed = now.timeIntervalSince(animation.start) / animation.travelDuration
    let easing = LiveMapAnimationScheduler.easing
    let head = easing.progress(atTime: elapsed)
    let tail = easing.progress(atTime: elapsed - Metrics.tailLag)
    guard head > tail else { return }

    let projected = animation.waypoints.compactMap { waypoint in
      projector.point(for: waypoint.coordinate).map { (point: $0, distance: waypoint.distanceMeters) }
    }
    guard projected.count == animation.waypoints.count, let total = projected.last?.distance, total > 0 else { return }
    let path = Self.subpath(projected, from: tail * total, to: head * total)
    guard let tailPoint = Self.point(projected, at: tail * total),
          let headPoint = Self.point(projected, at: head * total) else { return }

    let gradient = Gradient(colors: [color.opacity(0), color])
    let shading = GraphicsContext.Shading.linearGradient(gradient, startPoint: tailPoint, endPoint: headPoint)
    context.drawLayer { glow in
      glow.addFilter(.blur(radius: Metrics.glowBlur))
      glow.opacity = Metrics.glowOpacity
      glow.stroke(path, with: shading, style: StrokeStyle(lineWidth: Metrics.glowWidth, lineCap: .round))
    }
    context.stroke(path, with: shading, style: StrokeStyle(lineWidth: Metrics.streakWidth, lineCap: .round, lineJoin: .round))
  }

  /// The polyline between two distances along a route whose points carry geographic distances.
  private static func subpath(
    _ points: [(point: CGPoint, distance: CLLocationDistance)],
    from start: CLLocationDistance,
    to end: CLLocationDistance
  ) -> Path {
    var path = Path()
    guard let first = point(points, at: start) else { return path }
    path.move(to: first)
    for entry in points where entry.distance > start && entry.distance < end {
      path.addLine(to: entry.point)
    }
    if let last = point(points, at: end) {
      path.addLine(to: last)
    }
    return path
  }

  private static func point(
    _ points: [(point: CGPoint, distance: CLLocationDistance)],
    at distance: CLLocationDistance
  ) -> CGPoint? {
    guard let first = points.first else { return nil }
    if distance <= first.distance { return first.point }
    for (lower, upper) in zip(points, points.dropFirst()) where distance <= upper.distance {
      let span = upper.distance - lower.distance
      let fraction = span > 0 ? (distance - lower.distance) / span : 1
      return CGPoint(
        x: lower.point.x + (upper.point.x - lower.point.x) * fraction,
        y: lower.point.y + (upper.point.y - lower.point.y) * fraction
      )
    }
    return points.last?.point
  }

  // MARK: - Pulses

  private func drawPulse(
    _ crossing: LiveMapAnimationScheduler.Crossing,
    at center: CGPoint,
    color: Color,
    in context: inout GraphicsContext,
    now: Date
  ) {
    let age = now.timeIntervalSince(crossing.time)
    guard age >= 0, age < LiveMapAnimationScheduler.pulseDuration else { return }
    let isUncertain: Bool = if case let .hop(_, confidence) = crossing.kind { confidence.isUncertain } else { false }

    if reduceMotion {
      let fadeIn = min(1, age / Metrics.reducedFade)
      let fadeOut = 1 - max(0, (age - Metrics.fillSettle) / (Metrics.fillFade - Metrics.fillSettle))
      let opacity = fadeIn * fadeOut * (isUncertain ? Metrics.uncertainFillOpacity : 1)
      fill(center, radius: Metrics.pinRadius, color: color.opacity(opacity), in: &context)
      return
    }

    let fillOpacity = (1 - Self.progress(age - Metrics.fillSettle, over: Metrics.fillFade - Metrics.fillSettle))
      * (isUncertain ? Metrics.uncertainFillOpacity : 1)
    fill(center, radius: Metrics.pinRadius * Self.springScale(age), color: color.opacity(fillOpacity), in: &context)

    if isUncertain {
      ring(center, age: age, opacity: Metrics.uncertainRingOpacity, dashed: true, color: color, in: &context)
      return
    }

    let haloProgress = Self.progress(age, over: Metrics.haloDuration)
    if haloProgress < 1 {
      let scale = Metrics.haloStartScale + (Metrics.haloEndScale - Metrics.haloStartScale) * Self.easeOut(haloProgress)
      let opacity = Metrics.haloPeakOpacity * (haloProgress < Metrics.haloPeakProgress
        ? haloProgress / Metrics.haloPeakProgress
        : (1 - haloProgress) / (1 - Metrics.haloPeakProgress))
      fill(center, radius: Metrics.pinRadius * scale, color: color.opacity(opacity), in: &context)
    }
    ring(center, age: age, opacity: 1, dashed: false, color: color, in: &context)
    ring(center, age: age - Metrics.secondRingDelay, opacity: Metrics.secondRingOpacity, dashed: false, color: color, in: &context)
  }

  private func fill(_ center: CGPoint, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    context.fill(Path(ellipseIn: rect), with: .color(color))
  }

  /// An expanding ring whose stroke stays a hairline as it grows.
  private func ring(
    _ center: CGPoint,
    age: TimeInterval,
    opacity: Double,
    dashed: Bool,
    color: Color,
    in context: inout GraphicsContext
  ) {
    let progress = Self.progress(age, over: Metrics.ringDuration)
    guard age >= 0, progress < 1 else { return }
    let scale = Metrics.ringStartScale + (Metrics.ringEndScale - Metrics.ringStartScale) * Self.easeOut(progress)
    let radius = Metrics.pinRadius * scale
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let style = StrokeStyle(lineWidth: Metrics.hairline, dash: dashed ? Metrics.dash : [])
    context.stroke(Path(ellipseIn: rect), with: .color(color.opacity(opacity * (1 - progress))), style: style)
  }

  private static func progress(_ time: TimeInterval, over duration: TimeInterval) -> Double {
    min(1, max(0, time / duration))
  }

  /// Cubic ease-out.
  private static func easeOut(_ value: Double) -> Double {
    1 - pow(1 - value, 3)
  }

  /// Up to the peak by `fillRise`, back with a small undershoot, settled at 1 by `fillSettle`.
  private static func springScale(_ age: TimeInterval) -> CGFloat {
    if age < Metrics.fillRise {
      return 1 + (Metrics.fillPeakScale - 1) * easeOut(age / Metrics.fillRise)
    }
    let settle = progress(age - Metrics.fillRise, over: Metrics.fillSettle - Metrics.fillRise)
    let damped = cos(settle * .pi * Metrics.springHalfCycles) * (1 - settle)
    return 1 + (Metrics.fillPeakScale - 1) * damped
  }
}
