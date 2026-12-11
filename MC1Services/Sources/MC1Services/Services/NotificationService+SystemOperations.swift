import UserNotifications

public extension NotificationService {
  @MainActor
  struct SystemOperations {
    public let setBadgeCount: @MainActor (Int) async throws -> Void
    public let deliveredRequests: @MainActor () async -> [UNNotificationRequest]
    public let removeDeliveredNotifications: @MainActor ([String]) -> Void
    public let addNotificationRequest: @MainActor (UNNotificationRequest) async throws -> Void

    public init(
      setBadgeCount: @escaping @MainActor (Int) async throws -> Void,
      deliveredRequests: @escaping @MainActor () async -> [UNNotificationRequest],
      removeDeliveredNotifications: @escaping @MainActor ([String]) -> Void,
      addNotificationRequest: @escaping @MainActor (UNNotificationRequest) async throws -> Void = { request in
        try await UNUserNotificationCenter.current().add(request)
      }
    ) {
      self.setBadgeCount = setBadgeCount
      self.deliveredRequests = deliveredRequests
      self.removeDeliveredNotifications = removeDeliveredNotifications
      self.addNotificationRequest = addNotificationRequest
    }

    public static let live = Self(
      setBadgeCount: { try await UNUserNotificationCenter.current().setBadgeCount($0) },
      deliveredRequests: { await UNUserNotificationCenter.current().deliveredNotifications().map(\.request) },
      removeDeliveredNotifications: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0) }
    )
  }
}
