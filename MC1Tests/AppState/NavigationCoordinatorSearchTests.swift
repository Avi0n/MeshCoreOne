import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("Navigation Coordinator Search")
@MainActor
struct NavigationCoordinatorSearchTests {
  private static func makeContact(id: UUID = UUID()) -> ContactDTO {
    ContactDTO(
      id: id,
      radioID: UUID(),
      publicKey: Data(repeating: 0xAA, count: 32),
      name: "Alice",
      typeRawValue: ContactType.chat.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: 0,
      latitude: 0,
      longitude: 0,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  private static func makeChannel(id: UUID = UUID()) -> ChannelDTO {
    ChannelDTO(
      id: id,
      radioID: UUID(),
      index: 1,
      name: "Ops",
      secret: Data(repeating: 0x11, count: 16),
      isEnabled: true,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  private static func makeRoom(id: UUID = UUID(), isConnected: Bool) -> RemoteNodeSessionDTO {
    RemoteNodeSessionDTO(
      id: id,
      radioID: UUID(),
      publicKey: Data(repeating: 0xBB, count: 32),
      name: "Base Room",
      role: .roomServer,
      isConnected: isConnected,
      lastConnectedDate: nil,
      unreadCount: 0
    )
  }

  @Test
  func `navigateToChat and navigateToChannel carry sortDate and highlightTokens`() {
    let navigation = NavigationCoordinator()
    let contact = Self.makeContact()
    let channel = Self.makeChannel()
    let dmMessageID = UUID()
    let dmDate = Date(timeIntervalSince1970: 500)

    navigation.navigateToChat(
      with: contact,
      scrollToMessageID: dmMessageID,
      sortDate: dmDate,
      highlightTokens: ["beacon", "north"]
    )
    let dmTarget = navigation.takePendingScrollTargetRequest(matchingKind: .direct, conversationID: contact.id)
    #expect(dmTarget?.messageID == dmMessageID)
    #expect(dmTarget?.sortDate == dmDate)
    #expect(dmTarget?.highlightTokens == ["beacon", "north"])
    #expect(navigation.pendingScrollTarget == nil)

    let channelMessageID = UUID()
    let channelDate = Date(timeIntervalSince1970: 800)
    navigation.navigateToChannel(
      with: channel,
      scrollToMessageID: channelMessageID,
      sortDate: channelDate,
      highlightTokens: ["relay"]
    )
    let channelTarget = navigation.takePendingScrollTargetRequest(matchingKind: .channel, conversationID: channel.id)
    #expect(channelTarget?.messageID == channelMessageID)
    #expect(channelTarget?.sortDate == channelDate)
    #expect(channelTarget?.highlightTokens == ["relay"])
  }

  @Test
  func `allowDisconnectedHistory opens disconnected room with scroll target while default prompts auth`() {
    let navigation = NavigationCoordinator()
    let disconnected = Self.makeRoom(isConnected: false)
    let hitID = UUID()

    navigation.navigateToRoom(with: disconnected)
    #expect(navigation.chatsSelectedRoute == nil)
    #expect(navigation.pendingRoomAuthentication == disconnected)

    navigation.navigateToRoom(
      with: disconnected,
      scrollToMessageID: hitID,
      allowDisconnectedHistory: true,
      highlightTokens: ["generator"]
    )

    #expect(navigation.chatsSelectedRoute == .room(disconnected))
    #expect(navigation.pendingRoomAuthentication == nil)
    #expect(navigation.lastSelectedRoomIsConnected == false)

    navigation.refreshChatsSelection(from: [.room(disconnected)], retainingDirectContactIDs: nil)
    #expect(navigation.chatsSelectedRoute == .room(disconnected))
    #expect(navigation.pendingRoomAuthentication == nil)

    let taken = navigation.takePendingScrollTargetRequest(matchingKind: .room, conversationID: disconnected.id)
    #expect(taken?.messageID == hitID)
    #expect(taken?.highlightTokens == ["generator"])
  }
}
