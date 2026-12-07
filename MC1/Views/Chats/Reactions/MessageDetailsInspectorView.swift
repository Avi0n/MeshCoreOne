import MC1Services
import SwiftUI

struct MessageDetailsInspectorView: View {
  private enum Metrics {
    static let horizontalPadding: CGFloat = 16
    static let verticalPadding: CGFloat = 12
    static let sectionSpacing: CGFloat = 14
    static let metadataHeaderSpacing: CGFloat = 6
    static let metadataHeaderLeading: CGFloat = 4
    static let cardPadding: CGFloat = 14
  }

  @Environment(\.appState) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let message: MessageDTO
  let availability: MessageActionAvailability
  let summary: MessageDetailsSummary
  let arrivals: [MessagePathArrival]
  let repeats: [MessageRepeatDTO]?
  let pathViewModel: MessagePathViewModel
  @Binding var selectedArrivalID: UUID?

  @State private var showFullMap = false
  @State private var containerWidth: CGFloat = 0

  private var selectedBinding: Binding<UUID?> {
    Binding(
      get: { MessagePathArrivals.resolvedSelection(preferred: selectedArrivalID, arrivals: arrivals) },
      set: { selectedArrivalID = $0 }
    )
  }

  private var activeArrival: MessagePathArrival? {
    MessagePathArrivals.selectedArrival(preferred: selectedArrivalID, in: arrivals)
  }

  private var selectedNonFirstArrivalIndex: Int? {
    guard arrivals.count > 1,
          let activeArrival,
          let index = arrivals.firstIndex(where: { $0.id == activeArrival.id }),
          index > 0 else {
      return nil
    }
    return index
  }

  private var incomingArrivalCount: Int {
    if repeats == nil {
      max(arrivals.count, MessagePathArrivals.arrivalCount(for: message))
    } else {
      arrivals.count
    }
  }

  private var previewWidth: CGFloat {
    max(0, containerWidth - 2 * Metrics.horizontalPadding)
  }

  private var sender: MessagePathSender {
    MessagePathSender(message: message)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
        if availability.showsPathDetail {
          pathSection
        }

        VStack(alignment: .leading, spacing: Metrics.metadataHeaderSpacing) {
          Text(L10n.Chats.Chats.Message.Action.details)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .padding(.leading, Metrics.metadataHeaderLeading)

          ActionsMetadataCard(
            items: MessageMetadataItem.items(
              for: message,
              activeArrival: activeArrival,
              selectedArrivalIndex: selectedNonFirstArrivalIndex,
              arrivalCount: message.isOutgoing ? 1 : incomingArrivalCount
            )
          )
        }
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.vertical, Metrics.verticalPadding)
    }
    .navigationTitle(summary.title)
    .navigationBarTitleDisplayMode(.inline)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { containerWidth = $0 }
    .conditionalMessagePathMapPreviews(
      isEnabled: availability.showsPathDetail,
      sender: sender,
      arrivals: arrivals,
      selectedID: selectedBinding,
      showFullMap: $showFullMap,
      pathViewModel: pathViewModel,
      previewWidth: previewWidth
    )
  }

  @ViewBuilder
  private var pathSection: some View {
    if message.isOutgoing, repeats == nil {
      ActionsGroupedCard {
        ProgressView()
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(Metrics.cardPadding)
      }
    } else if message.isOutgoing, arrivals.isEmpty {
      ActionsGroupedCard {
        ContentUnavailableView(
          L10n.Chats.Chats.Repeats.EmptyState.title,
          systemImage: "arrow.triangle.branch",
          description: Text(L10n.Chats.Chats.Repeats.EmptyState.description)
        )
        .padding(Metrics.cardPadding)
      }
    } else {
      if arrivals.count > 1 {
        MessagePathArrivalCapsules(
          arrivals: arrivals,
          selectedID: selectedBinding,
          reduceMotion: reduceMotion
        )
      }

      MessagePathPreviewRow(
        sender: sender,
        arrival: activeArrival,
        pathViewModel: pathViewModel,
        previewWidth: previewWidth,
        onShowFullMap: { showFullMap = true }
      )

      if let activeArrival {
        ActionsGroupedCard {
          VStack(alignment: .leading, spacing: 0) {
            MessagePathContent(
              sender: sender,
              arrival: activeArrival,
              viewModel: pathViewModel,
              receiverName: appState.connectedDevice?.nodeName ?? L10n.Chats.Chats.Path.Receiver.you,
              userLocation: appState.bestAvailableLocation
            )
          }
          .padding(Metrics.cardPadding)
        }
      }
    }
  }
}

private extension View {
  @ViewBuilder
  func conditionalMessagePathMapPreviews(
    isEnabled: Bool,
    sender: MessagePathSender,
    arrivals: [MessagePathArrival],
    selectedID: Binding<UUID?>,
    showFullMap: Binding<Bool>,
    pathViewModel: MessagePathViewModel,
    previewWidth: CGFloat
  ) -> some View {
    if isEnabled {
      messagePathMapPreviews(
        sender: sender,
        arrivals: arrivals,
        selectedID: selectedID,
        showFullMap: showFullMap,
        pathViewModel: pathViewModel,
        previewWidth: previewWidth
      )
    } else {
      self
    }
  }
}
