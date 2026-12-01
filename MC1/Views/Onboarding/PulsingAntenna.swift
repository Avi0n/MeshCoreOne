import SwiftUI

struct PulsingAntenna: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Image(systemName: "antenna.radiowaves.left.and.right")
      .font(.system(size: OnboardingMetrics.heroSize / 2))
      .foregroundStyle(.tint)
      .frame(height: OnboardingMetrics.heroSize)
      .symbolEffect(.pulse, isActive: !reduceMotion && scenePhase == .active)
      .accessibilityHidden(true)
  }
}
