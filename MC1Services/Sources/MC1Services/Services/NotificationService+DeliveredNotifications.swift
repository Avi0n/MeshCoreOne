import Foundation
import UserNotifications

public extension NotificationService {
  static func deliveredNotificationIdentifiers(
    forContactID contactID: UUID, systemOperations: SystemOperations = .live
  ) async -> [String] {
    await deliveredNotificationIdentifiers(forContactIDs: [contactID], systemOperations: systemOperations)
  }

  static func deliveredNotificationIdentifiers(
    forContactIDs contactIDs: Set<UUID>, systemOperations: SystemOperations = .live
  ) async -> [String] {
    guard !contactIDs.isEmpty else { return [] }
    let ids = Set(contactIDs.map(\.uuidString))
    return await deliveredNotificationIdentifiers(systemOperations: systemOperations) { request in
      guard let contactID = request.content.userInfo["contactID"] as? String else { return false }
      return ids.contains(contactID)
    }
  }

  static func deliveredNotificationIdentifiers(
    forChannelIndex channelIndex: UInt8, radioID: UUID, systemOperations: SystemOperations = .live
  ) async -> [String] {
    await deliveredNotificationIdentifiers(
      forChannelIndices: [channelIndex], radioID: radioID, systemOperations: systemOperations
    )
  }

  static func deliveredNotificationIdentifiers(
    forChannelIndices channelIndices: Set<UInt8>, radioID: UUID, systemOperations: SystemOperations = .live
  ) async -> [String] {
    guard !channelIndices.isEmpty else { return [] }
    let targets = Set(channelIndices.map(Int.init))
    let radioIDString = radioID.uuidString
    return await deliveredNotificationIdentifiers(systemOperations: systemOperations) { request in
      let userInfo = request.content.userInfo
      guard let index = userInfo["channelIndex"] as? Int else { return false }
      return targets.contains(index) && userInfo["radioID"] as? String == radioIDString
    }
  }

  static func deliveredNotificationIdentifiers(
    forRoomSessionID sessionID: UUID, systemOperations: SystemOperations = .live
  ) async -> [String] {
    await deliveredNotificationIdentifiers(systemOperations: systemOperations) { request in
      request.content.userInfo["sessionID"] as? String == sessionID.uuidString
    }
  }

  private static func deliveredNotificationIdentifiers(
    systemOperations: SystemOperations, matching: (UNNotificationRequest) -> Bool
  ) async -> [String] {
    let requests = await systemOperations.deliveredRequests()
    return requests.filter(matching).map(\.identifier)
  }
}
