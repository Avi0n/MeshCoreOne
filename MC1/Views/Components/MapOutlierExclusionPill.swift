import Accessibility
import MapKit
import SwiftUI

struct MapOutlierExclusionPill: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let notice: MapOutlierNotice?
  let onShowAll: (MKCoordinateRegion) -> Void
  let onDismiss: () -> Void

  private static let transitionDuration = 0.25
  private static let horizontalPadding: CGFloat = 12
  private static let trailingPadding: CGFloat = 6
  private static let verticalPadding: CGFloat = 6
  private static let minimumHitTarget: CGFloat = 44
  private static let contentSpacing: CGFloat = 6
  private static let shadowOpacity = 0.15
  private static let shadowRadius: CGFloat = 4
  private static let shadowYOffset: CGFloat = 2

  private var visibilityAnimation: Animation? {
    reduceMotion ? nil : .snappy(duration: Self.transitionDuration)
  }

  private var pillTransition: AnyTransition {
    reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
  }

  var body: some View {
    ZStack {
      if let notice {
        HStack(spacing: Self.contentSpacing) {
          Button {
            onShowAll(notice.fullRegion)
          } label: {
            HStack(spacing: Self.contentSpacing) {
              Image(systemName: "scope")
                .accessibilityHidden(true)
              Text(L10n.Map.Map.Outlier.excluded(notice.excludedCount))
              Text("·")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
              Text(L10n.Map.Map.Outlier.showAll)
                .foregroundStyle(Color.accentColor)
            }
            .multilineTextAlignment(.center)
            .padding(.leading, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .frame(minHeight: Self.minimumHitTarget)
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityElement(children: .combine)
          .accessibilityHint(L10n.Map.Map.Outlier.showAllHint)

          Button(action: onDismiss) {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
              .frame(minWidth: Self.minimumHitTarget, minHeight: Self.minimumHitTarget)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.Map.Map.Outlier.dismiss)
        }
        .font(.subheadline.weight(.medium))
        .padding(.trailing, Self.trailingPadding)
        .liquidGlass(in: .capsule)
        .shadow(color: .black.opacity(Self.shadowOpacity), radius: Self.shadowRadius, y: Self.shadowYOffset)
        .transition(pillTransition)
      }
    }
    .animation(visibilityAnimation, value: notice?.id)
  }

  fileprivate struct AutoDismissModifier: ViewModifier {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    let notice: MapOutlierNotice?
    let onDismiss: () -> Void

    private static let autoDismissDelay: Duration = .seconds(5)

    func body(content: Content) -> some View {
      content.task(id: notice?.id) {
        guard let notice else { return }
        if voiceOverEnabled {
          var announcement = AttributedString(L10n.Map.Map.Outlier.excluded(notice.excludedCount))
          announcement.accessibilitySpeechAnnouncementPriority = .low
          AccessibilityNotification.Announcement(announcement).post()
        }
        guard !voiceOverEnabled, !switchControlEnabled else { return }
        try? await Task.sleep(for: Self.autoDismissDelay)
        guard !Task.isCancelled else { return }
        onDismiss()
      }
    }
  }
}

extension View {
  func mapOutlierNoticeAutoDismiss(
    notice: MapOutlierNotice?,
    onDismiss: @escaping () -> Void
  ) -> some View {
    modifier(MapOutlierExclusionPill.AutoDismissModifier(notice: notice, onDismiss: onDismiss))
  }
}
