import Foundation
import MapLibre
@testable import MC1
import Testing

extension OfflineMapServiceTests {
  @Test
  func `activation is deferred, configures the network first, and runs once`() throws {
    let storage = try OfflineMapTestStorage()
    var events: [String] = []
    let service = try OfflineMapService(
      storageProvider: {
        events.append("storage")
        return storage
      },
      configureNetwork: { events.append("network") },
      defaults: makeDefaults()
    )
    #expect(events.isEmpty)
    service.activateIfNeeded()
    service.activateIfNeeded()
    #expect(events == ["network", "storage"])
    #expect(service.hasInitializedStorage)
    #expect(service.hasStartedNetworkMonitoring)
  }

  @Test
  func `inert service ignores every activation path`() throws {
    let defaults = try makeDefaults()
    defaults.set(true, forKey: "offlineMapHasPendingDownloads")
    var storageRequests = 0
    let service = OfflineMapService(
      isInert: true,
      storageProvider: {
        storageRequests += 1
        return MLNOfflineStorage.shared
      },
      configureNetwork: {},
      defaults: defaults
    )
    service.startNetworkMonitoringIfNeeded()
    service.activateIfNeeded()
    service.resumePendingPacksIfNeeded()
    #expect(storageRequests == 0)
    #expect(!service.hasStartedNetworkMonitoring)
    #expect(!service.hasInitializedStorage)
  }

  @Test
  func `foreground resume skips MapLibre when no pending download was recorded`() throws {
    let defaults = try makeDefaults()
    defaults.set(false, forKey: "offlineMapHasPendingDownloads")
    var storageRequests = 0
    let service = OfflineMapService(
      storageProvider: {
        storageRequests += 1
        return MLNOfflineStorage.shared
      },
      configureNetwork: {},
      defaults: defaults
    )
    service.resumePendingPacksIfNeeded()
    #expect(storageRequests == 0)
    #expect(!service.hasInitializedStorage)
  }

  @Test
  func `first foreground after upgrade resumes an interrupted download and records it`() throws {
    let defaults = try makeDefaults()
    let pack = OfflineMapTestPack(regionID: 12, state: .inactive)
    let storage = try OfflineMapTestStorage(packs: [pack])
    let service = OfflineMapService(storageProvider: { storage }, configureNetwork: {}, defaults: defaults)
    service.resumePendingPacksIfNeeded()
    #expect(service.hasInitializedStorage)
    #expect(pack.resumeCount == 1)
    #expect(defaults.bool(forKey: "offlineMapHasPendingDownloads"))
  }

  @Test
  func `first foreground with no packs records none pending so the next launch skips MapLibre`() throws {
    let defaults = try makeDefaults()
    let storage = try OfflineMapTestStorage(packs: [])
    var storageRequests = 0
    let first = OfflineMapService(
      storageProvider: {
        storageRequests += 1
        return storage
      },
      configureNetwork: {},
      defaults: defaults
    )
    first.resumePendingPacksIfNeeded()
    #expect(storageRequests == 1)
    #expect(defaults.object(forKey: "offlineMapHasPendingDownloads") as? Bool == false)

    let next = OfflineMapService(
      storageProvider: {
        storageRequests += 1
        return storage
      },
      configureNetwork: {},
      defaults: defaults
    )
    next.resumePendingPacksIfNeeded()
    #expect(storageRequests == 1)
    #expect(!next.hasInitializedStorage)
  }

  @Test
  func `network monitoring starts without opening storage`() throws {
    var storageRequests = 0
    let service = try OfflineMapService(
      storageProvider: {
        storageRequests += 1
        return MLNOfflineStorage.shared
      },
      configureNetwork: {},
      defaults: makeDefaults()
    )
    service.startNetworkMonitoringIfNeeded()
    #expect(service.hasStartedNetworkMonitoring)
    #expect(!service.hasInitializedStorage)
    #expect(storageRequests == 0)
  }
}
