import MapLibre

enum OfflineMapNetwork {
  @MainActor private static var isConfigured = false

  /// Installs `OfflineMapURLProtocol` once, before the first MapLibre runtime use.
  @MainActor
  static func configureIfNeeded() {
    guard !isConfigured else { return }
    guard let configuration = MLNNetworkConfiguration.sharedManager.sessionConfiguration else { return }
    isConfigured = true
    var protocols = configuration.protocolClasses ?? []
    guard !protocols.contains(where: { $0 == OfflineMapURLProtocol.self }) else { return }
    protocols.insert(OfflineMapURLProtocol.self, at: 0)
    configuration.protocolClasses = protocols
    MLNNetworkConfiguration.sharedManager.sessionConfiguration = configuration
  }
}
