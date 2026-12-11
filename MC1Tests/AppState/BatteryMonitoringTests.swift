import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import Testing
import UserNotifications

@Suite("Battery Monitoring Tests")
@MainActor
struct BatteryMonitoringTests {
  // MARK: - Default State

  @Test
  func `deviceBattery is nil by default`() {
    let appState = AppState()
    #expect(appState.batteryMonitor.deviceBattery == nil)
  }

  @Test
  func `activeBatteryOCVArray returns liIon default when no device connected`() {
    let appState = AppState()
    #expect(appState.batteryMonitor.activeBatteryOCVArray(for: appState.connectedDevice) == OCVPreset.liIon.ocvArray)
  }

  // MARK: - fetchDeviceBattery

  @Test
  func `fetchDeviceBattery is no-op when services is nil`() async {
    let appState = AppState()

    await appState.batteryMonitor.fetchDeviceBattery(services: appState.services, device: appState.connectedDevice)

    #expect(appState.batteryMonitor.deviceBattery == nil)
  }

  @Test
  func `fetchDeviceBattery does not crash when called on fresh state`() async {
    let appState = AppState()
    #expect(appState.services == nil)

    // Should not throw or crash
    await appState.batteryMonitor.fetchDeviceBattery(services: appState.services, device: appState.connectedDevice)
    #expect(appState.batteryMonitor.deviceBattery == nil)
  }

  // MARK: - Battery State Observation

  @Test
  func `deviceBattery can be set directly for testing`() {
    let appState = AppState()
    let battery = BatteryInfo(level: 3700)

    appState.batteryMonitor.deviceBattery = battery

    #expect(appState.batteryMonitor.deviceBattery == battery)
    #expect(appState.batteryMonitor.deviceBattery?.level == 3700)
  }

  @Test
  func `deviceBattery can be cleared`() {
    let appState = AppState()
    appState.batteryMonitor.deviceBattery = BatteryInfo(level: 3700)

    appState.batteryMonitor.deviceBattery = nil

    #expect(appState.batteryMonitor.deviceBattery == nil)
  }

  @Test
  func `clearFetchedBattery clears cached deviceBattery on disconnect`() {
    let appState = AppState()
    appState.batteryMonitor.deviceBattery = BatteryInfo(level: 3920)

    appState.batteryMonitor.clearFetchedBattery()

    #expect(appState.batteryMonitor.deviceBattery == nil)
  }

  @Test
  func `appState gates battery refresh loop on scene phase`() {
    let appState = AppState()
    defer { appState.shutdown() }
    let radioID = UUID()
    let session = MeshCoreSession(transport: MockTransport())
    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    let device = DeviceDTO(
      from: Device(radioID: radioID, publicKey: Data(repeating: 0x13, count: 32), nodeName: "ForegroundRadio")
    )
    appState.connectionManager.persistConnection(deviceID: device.id, radioID: radioID, deviceName: "ForegroundRadio")
    appState.connectionManager.setTestState(services: services, session: session, connectedDevice: device)

    appState.scenePhaseOverride = .background
    appState.batteryMonitor.startRefreshLoop(services: services, device: device)
    #expect(!appState.batteryMonitor.isRefreshLoopActiveForTesting)

    appState.scenePhaseOverride = .active
    appState.batteryMonitor.startRefreshLoop(services: services, device: device)
    #expect(appState.batteryMonitor.isRefreshLoopActiveForTesting)

    appState.batteryMonitor.stop()
    #expect(!appState.batteryMonitor.isRefreshLoopActiveForTesting)
  }

  @Test
  func `fetchDeviceBattery fires onBatteryChanged only when percentage changes`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let radioID = UUID()
    let radio = ConnectionTestRadioTransport()
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    let device = DeviceDTO(
      from: Device(radioID: radioID, publicKey: Data(repeating: 0x14, count: 32), nodeName: "BatteryRadio")
    )
    appState.connectionManager.persistConnection(deviceID: device.id, radioID: radioID, deviceName: "BatteryRadio")
    appState.connectionManager.setTestState(services: services, session: session, connectedDevice: device)

    var notifications: [Int] = []
    let ocv = appState.batteryMonitor.activeBatteryOCVArray(for: device)
    appState.batteryMonitor.onBatteryChanged = { battery in
      notifications.append(battery.percentage(using: ocv))
    }

    await appState.batteryMonitor.fetchDeviceBattery(services: services, device: device)
    #expect(notifications.count == 1)

    await appState.batteryMonitor.fetchDeviceBattery(services: services, device: device)
    #expect(notifications.count == 1)

    await radio.setResponsePackets(for: .getBattery, packets: [Data([ResponseCode.battery.rawValue, 0x68, 0x10])])
    await appState.batteryMonitor.fetchDeviceBattery(services: services, device: device)
    #expect(notifications.count == 2)
    #expect(notifications.last == 100)
  }

  @Test
  func `fetchBatteryIfOverdue backs off after a failed BLE read`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }
    let radioID = UUID()
    let radio = ConnectionTestRadioTransport()
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    let device = DeviceDTO(
      from: Device(radioID: radioID, publicKey: Data(repeating: 0x15, count: 32), nodeName: "BackoffRadio")
    )
    appState.connectionManager.persistConnection(deviceID: device.id, radioID: radioID, deviceName: "BackoffRadio")
    appState.connectionManager.setTestState(services: services, session: session, connectedDevice: device)

    let t0 = Date.now
    await radio.setSendError(MeshCoreError.notConnected, for: .getBattery)
    await appState.batteryMonitor.fetchBatteryIfOverdue(services: services, device: device, now: t0)
    let failedCount = await radio.failedSendCount
    let initialSentCount = await radio.sentData.count { $0.first == CommandCode.getBattery.rawValue }
    #expect(failedCount == 1)
    #expect(initialSentCount == 0)

    await radio.setSendError(nil, for: .getBattery)
    await appState.batteryMonitor.fetchBatteryIfOverdue(
      services: services,
      device: device,
      now: t0.addingTimeInterval(30)
    )
    let duringBackoffCount = await radio.sentData.count { $0.first == CommandCode.getBattery.rawValue }
    #expect(duringBackoffCount == 0)

    await appState.batteryMonitor.fetchBatteryIfOverdue(
      services: services,
      device: device,
      now: t0.addingTimeInterval(BatteryMonitor.backgroundFailureBackoffSeconds + 1)
    )
    let afterBackoffCount = await radio.sentData.count { $0.first == CommandCode.getBattery.rawValue }
    #expect(afterBackoffCount == 1)
  }

  @Test
  func `reconnect keeps a sent alert and another radio still alerts`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }

    try await setPercent(18, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
    let request = try #require(harness.recorder.requests.first)
    #expect(request.identifier == "low-battery-\(harness.device.radioID.uuidString)")
    #expect(request.content.title == "Low Battery")
    #expect(request.content.body == "AlertRadio battery is at 18%")
    #expect(request.content.userInfo["radioID"] as? String == harness.device.radioID.uuidString)

    harness.monitor.clearFetchedBattery()
    harness.monitor.stop()
    try await setPercent(16, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)

    let otherID = UUID()
    let other = DeviceDTO(
      from: Device(radioID: otherID, publicKey: Data(repeating: 0x44, count: 32), nodeName: "OtherRadio")
    )
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: other)
    #expect(harness.recorder.requests.count == 2)
    #expect(harness.recorder.requests.last?.identifier == "low-battery-\(otherID.uuidString)")
    #expect(harness.recorder.requests.last?.content.body == "OtherRadio battery is at 16%")
  }

  @Test
  func `voltage sag does not repeat an alert and recovery does`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }

    try await setPercent(20, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)

    try await setPercent(24, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    try await setPercent(20, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)

    try await setPercent(25, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)

    try await setPercent(19, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 2)
    #expect(harness.recorder.requests.last?.content.body == "AlertRadio battery is at 19%")
  }

  @Test
  func `a drop through both levels posts once and the floor alerts later`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }

    try await setPercent(40, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.isEmpty)

    try await setPercent(4, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
    #expect(harness.recorder.requests.last?.content.body == "AlertRadio battery is at 4%")
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
  }

  @Test
  func `the critical floor alerts after the chosen threshold`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }

    try await setPercent(30, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    try await setPercent(12, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
    #expect(harness.recorder.requests.last?.content.body == "AlertRadio battery is at 12%")

    try await setPercent(5, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 2)
    #expect(harness.recorder.requests.last?.content.body == "AlertRadio battery is at 5%")
  }

  @Test
  func `a stored threshold replaces the 20 percent default`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }
    harness.defaults.set(10, forKey: AppStorageKey.lowBatteryThreshold.rawValue)

    try await setPercent(15, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.isEmpty)

    try await setPercent(10, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
    #expect(harness.recorder.requests.last?.content.body == "AlertRadio battery is at 10%")
  }

  @Test
  func `disabled and unauthorized readings rearm without suppressing the next alert`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }

    harness.notificationService.setAuthorizedForTesting(false)
    try await setPercent(15, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.isEmpty)
    harness.notificationService.setAuthorizedForTesting(true)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)

    harness.defaults.set(false, forKey: AppStorageKey.notifyLowBattery.rawValue)
    try await setPercent(30, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
    harness.defaults.set(true, forKey: AppStorageKey.notifyLowBattery.rawValue)
    try await setPercent(15, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 2)
  }

  @Test
  func `a missing battery never alerts`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }
    await harness.radio.setResponsePackets(
      for: .getBattery,
      packets: [Data([ResponseCode.battery.rawValue, 0, 0])]
    )
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.monitor.deviceBattery?.level == 0)
    #expect(harness.recorder.requests.isEmpty)
  }

  @Test
  func `start fetch and missed check share one alert`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }
    try await setPercent(16, on: harness.radio)

    harness.monitor.start(services: harness.services, device: harness.device)
    await harness.monitor.waitForBootstrapForTesting()
    #expect(harness.recorder.requests.count == 1)

    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    await harness.monitor.checkMissedBatteryThreshold(device: harness.device, services: harness.services)
    #expect(harness.recorder.requests.count == 1)
  }

  @Test
  func `a missed check keeps the last reading when the radio read fails`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }
    try await setPercent(40, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    let reading = try #require(harness.monitor.deviceBattery)

    await harness.radio.setSendError(MeshCoreError.notConnected, for: .getBattery)
    await harness.monitor.checkMissedBatteryThreshold(device: harness.device, services: harness.services)
    #expect(harness.monitor.deviceBattery == reading)

    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.monitor.deviceBattery == nil)
  }

  @Test
  func `a rejected alert can post on the next reading`() async throws {
    let harness = try await makeAlertHarness()
    defer { harness.cleanup() }
    harness.recorder.shouldFail = true
    try await setPercent(15, on: harness.radio)
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.isEmpty)

    harness.recorder.shouldFail = false
    await harness.monitor.fetchDeviceBattery(services: harness.services, device: harness.device)
    #expect(harness.recorder.requests.count == 1)
  }

  private func makeAlertHarness() async throws -> LowBatteryAlertHarness {
    let suiteName = "battery.alert.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    let appState = AppState(defaults: defaults)
    let monitor = appState.batteryMonitor
    let radioID = UUID()
    let radio = ConnectionTestRadioTransport()
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    let recorder = LowBatteryNotificationRecorder()
    let notificationService = NotificationService(
      notificationDefaults: defaults,
      systemOperations: recorder.operations
    )
    notificationService.setAuthorizedForTesting(true)
    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID,
      notificationService: notificationService
    )
    let device = DeviceDTO(
      from: Device(radioID: radioID, publicKey: Data(repeating: 0x21, count: 32), nodeName: "AlertRadio")
    )
    appState.connectionManager.persistConnection(deviceID: device.id, radioID: radioID, deviceName: "AlertRadio")
    appState.connectionManager.setTestState(services: services, session: session, connectedDevice: device)
    return LowBatteryAlertHarness(
      appState: appState,
      monitor: monitor,
      defaults: defaults,
      suiteName: suiteName,
      radio: radio,
      services: services,
      device: device,
      recorder: recorder,
      notificationService: notificationService
    )
  }

  private func setPercent(_ percent: Int, on radio: ConnectionTestRadioTransport) async throws {
    let level = try millivolts(percent: percent)
    await radio.setResponsePackets(
      for: .getBattery,
      packets: [Data([
        ResponseCode.battery.rawValue,
        UInt8(level & 0xFF),
        UInt8((level >> 8) & 0xFF)
      ])]
    )
  }

  private func millivolts(percent: Int) throws -> Int {
    let curve = OCVPreset.liIon.ocvArray
    let match = (2500...4500).last { BatteryInfo(level: $0).percentage(using: curve) == percent }
    return try #require(match)
  }
}

@MainActor
private struct LowBatteryAlertHarness {
  let appState: AppState
  let monitor: BatteryMonitor
  let defaults: UserDefaults
  let suiteName: String
  let radio: ConnectionTestRadioTransport
  let services: ServiceContainer
  let device: DeviceDTO
  let recorder: LowBatteryNotificationRecorder
  let notificationService: NotificationService

  func cleanup() {
    monitor.stop()
    appState.shutdown()
    defaults.removePersistentDomain(forName: suiteName)
  }
}

@MainActor
private final class LowBatteryNotificationRecorder {
  var requests: [UNNotificationRequest] = []
  var shouldFail = false
  private(set) var operations: NotificationService.SystemOperations!

  init() {
    operations = NotificationService.SystemOperations(
      setBadgeCount: { _ in },
      deliveredRequests: { [] },
      removeDeliveredNotifications: { _ in },
      addNotificationRequest: { [weak self] request in
        guard let self else { return }
        if self.shouldFail {
          throw LowBatteryPostError()
        }
        self.requests.append(request)
      }
    )
  }
}

private struct LowBatteryPostError: Error {}
