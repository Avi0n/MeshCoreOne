import Foundation
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing
import UIKit

@Observable
@MainActor
private final class MapTimeWindowHostModel {
  var scenePhase: ScenePhase = .active
}

@Suite("MapView Time-Window Gating", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MapViewTimeWindowGatingTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private static let hour: TimeInterval = 3600

  private final class MutableDateClock {
    var date: Date
    init(_ date: Date) {
      self.date = date
    }
  }

  private struct ObserverHostView: View {
    let appState: AppState
    let model: MapTimeWindowHostModel
    let lastHeard: MapLastHeardRange
    let viewModel: MapViewModel

    var body: some View {
      Color.clear
        .background {
          MapTimeWindowRefreshObserver(lastHeard: lastHeard, viewModel: viewModel)
        }
        .environment(\.appState, appState)
        .environment(\.scenePhase, model.scenePhase)
    }
  }

  private static func makeContact(id: UUID, radioID: UUID, heardAt date: Date) -> ContactDTO {
    ContactDTO(
      id: id,
      radioID: radioID,
      publicKey: Data(repeating: 0x22, count: 32),
      name: "Repeater Alpha",
      typeRawValue: ContactType.repeater.rawValue,
      flags: 0,
      outPathLength: PacketBuilder.floodPathSentinel,
      outPath: Data(repeating: 0x11, count: 8),
      lastAdvertTimestamp: 0,
      latitude: 37,
      longitude: -122,
      lastModified: 0,
      lastHeardTimestamp: UInt32(date.timeIntervalSince1970),
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0,
      unreadMentionCount: 0,
      ocvPreset: nil,
      customOCVArrayString: nil
    )
  }

  @Test
  func `returning to map tab or active phase refreshes aged-out pins immediately`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    appState.navigation.selectedTab = AppTab.chats.rawValue

    let radioID = UUID()
    let contactID = UUID()
    let container = try PersistenceStore.createContainer(inMemory: true)
    let dataStore = PersistenceStore(modelContainer: container)
    try await dataStore.saveContact(
      Self.makeContact(id: contactID, radioID: radioID, heardAt: Self.now.addingTimeInterval(-30 * 60))
    )

    let lastHeard = MapLastHeardRange.within(MapDuration(1, .hours))
    let clock = MutableDateClock(Self.now)
    let viewModel = MapViewModel(now: { clock.date })
    viewModel.configure(dataStore: { dataStore }, radioID: { radioID }, radioLocation: { nil })
    await viewModel.loadMapData(filter: MapFilterState(lastHeard: lastHeard))
    #expect(viewModel.visibleContacts.map(\.id) == [contactID])

    let model = MapTimeWindowHostModel()
    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 320, height: 240),
      root: ObserverHostView(appState: appState, model: model, lastHeard: lastHeard, viewModel: viewModel)
    )
    defer { host.close() }
    host.layout()

    clock.date = Self.now.addingTimeInterval(Self.hour)
    #expect(viewModel.visibleContacts.map(\.id) == [contactID])

    appState.navigation.selectedTab = AppTab.map.rawValue
    try await waitUntil(timeout: .seconds(2), "returning to map tab should refresh expired pins") {
      host.window.layoutIfNeeded()
      return viewModel.visibleContacts.isEmpty
    }

    try await dataStore.saveContact(
      Self.makeContact(id: contactID, radioID: radioID, heardAt: clock.date.addingTimeInterval(-30 * 60))
    )
    await viewModel.loadMapData(filter: MapFilterState(lastHeard: lastHeard))
    #expect(viewModel.visibleContacts.map(\.id) == [contactID])

    model.scenePhase = .inactive
    host.layout()
    clock.date = clock.date.addingTimeInterval(Self.hour)

    model.scenePhase = .active
    try await waitUntil(timeout: .seconds(2), "returning to active scene should refresh expired pins") {
      host.window.layoutIfNeeded()
      return viewModel.visibleContacts.isEmpty
    }
  }
}
