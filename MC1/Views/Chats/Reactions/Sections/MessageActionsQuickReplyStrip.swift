import MC1Services
import SwiftUI

struct MessageActionsQuickReplyStrip: View {
  let message: MessageDTO
  let wireSenderName: String?
  let activeRegionName: String?
  let activeArrival: MessagePathArrival?
  let selectedArrivalIndex: Int?
  let arrivalCount: Int
  let pathViewModel: MessagePathViewModel
  let onSelect: (String) -> Void
  let onCustomize: () -> Void

  @Environment(\.appState) private var appState
  @Environment(\.scenePhase) private var scenePhase

  private var needsClock: Bool {
    appState.quickRepliesStore.messageReplyTokens.contains(where: \.usesCurrentTime)
  }

  private var needsHopNames: Bool {
    let tokens = appState.quickRepliesStore.messageReplyTokens
    return tokens.contains(.firstHopName) || tokens.contains(.lastHopName)
  }

  private func exactRepeaterName(for hopData: Data?) -> String? {
    guard let hopData, !pathViewModel.isLoading else { return nil }
    let resolution = pathViewModel.repeaterResolution(
      for: hopData,
      userLocation: appState.bestAvailableLocation
    )
    guard resolution.matchKind == .exact else { return nil }
    return resolution.displayName
  }

  var body: some View {
    TimelineView(ForegroundMinuteSchedule(isPaused: !needsClock || scenePhase == .background)) { timeline in
      let requiredTokens = appState.quickRepliesStore.messageReplyTokens
      let hops = needsHopNames ? (activeArrival?.pathHops ?? []) : []
      let firstHopName = exactRepeaterName(for: hops.first?.data)
      let lastHopName = exactRepeaterName(for: hops.last?.data)
      let context = QuickReplyContext.makeReply(
        message: message,
        activeArrival: activeArrival,
        arrivalCount: arrivalCount,
        wireSenderName: wireSenderName,
        activeRegionName: activeRegionName,
        firstHopName: firstHopName,
        lastHopName: lastHopName,
        appState: appState,
        requiredTokens: requiredTokens,
        now: timeline.date
      )
      let format = appState.quickRepliesStore.pathFormat
      let items: [ActionsQuickReplySection.Item] = appState.quickRepliesStore.messageReplyTemplates.compactMap { template in
        guard let text = QuickReplyResolver.resolve(template, context: context, format: format) else {
          return nil
        }
        return ActionsQuickReplySection.Item(id: template.id, text: text)
      }

      if !items.isEmpty {
        ActionsQuickReplySection(
          items: items,
          selectedArrivalIndex: selectedArrivalIndex,
          onSelect: onSelect,
          onCustomize: onCustomize
        )
      }
    }
  }
}
