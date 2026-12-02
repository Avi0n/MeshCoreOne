import CoreBluetooth
import Foundation
@testable import MC1Services
import ObjectiveC
import Testing

/// Verifies callback handlers preserve bond-invalidation errors as authentication failures
/// and retain nil for a clean disconnect.
@Suite("BLEStateMachine disconnection error mapping")
struct BLEStateMachineDisconnectionMappingTests {
  /// A CoreBluetooth error every mapped site must surface as `.authenticationFailed`.
  private var bondInvalidationError: NSError {
    NSError(domain: CBErrorDomain, code: CBError.peerRemovedPairingInformation.rawValue)
  }

  private func makeCharacteristic(_ uuidString: String) -> CBMutableCharacteristic {
    CBMutableCharacteristic(
      type: CBUUID(string: uuidString),
      properties: [.notify],
      value: nil,
      permissions: [.readable]
    )
  }

  /// Installs a recording `BLELifecycleEvent.disconnected` handler and returns the box collecting
  /// every `(deviceID, error)` pair it receives.
  private func recordDisconnections(on sm: BLEStateMachine) async -> DisconnectionRecorder {
    let recorder = DisconnectionRecorder()
    await sm.setLifecycleEventHandler { event, _ in
      guard case let .disconnected(origin, error) = event else { return }
      recorder.append(deviceID: origin.deviceID, error: error)
    }
    return recorder
  }

  private func expectSingleAuthFailure(_ recorder: DisconnectionRecorder, deviceID: UUID) {
    #expect(recorder.events.count == 1)
    #expect(recorder.events.first?.deviceID == deviceID)
    guard case .authenticationFailed = recorder.events.first?.error as? BLEError else {
      Issue.record("Expected BLEError.authenticationFailed, got \(String(describing: recorder.events.first?.error))")
      return
    }
  }

  // MARK: - handleDidFailToConnect (.autoReconnecting)

  @Test
  func `failed auto-reconnect maps a bond-invalidation error to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeAutoReconnecting(peripheral: peripheral)

    await sm.handleDidFailToConnect(peripheral, error: bondInvalidationError)

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
    #expect(await sm.currentPhase.name == "idle")
  }

  // MARK: - handleDidDisconnect full disconnect (.connected / .autoReconnecting)

  @Test
  func `full disconnect while connected maps a bond-invalidation error to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeConnected(peripheral: peripheral)

    await sm.handleDidDisconnect(
      peripheral,
      timestamp: CFAbsoluteTimeGetCurrent(),
      isReconnecting: false,
      error: bondInvalidationError
    )

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
  }

  @Test
  func `full disconnect while connected preserves a nil error as nil`() async {
    let sm = BLEStateMachine()
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeConnected(peripheral: peripheral)

    await sm.handleDidDisconnect(
      peripheral,
      timestamp: CFAbsoluteTimeGetCurrent(),
      isReconnecting: false,
      error: nil
    )

    #expect(recorder.events.count == 1)
    #expect(recorder.events.first?.deviceID == peripheral.identifier)
    #expect(recorder.events.first?.error == nil)
  }

  @Test
  func `full disconnect while auto-reconnecting maps a bond-invalidation error to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeAutoReconnecting(peripheral: peripheral)

    await sm.handleDidDisconnect(
      peripheral,
      timestamp: CFAbsoluteTimeGetCurrent(),
      isReconnecting: false,
      error: bondInvalidationError
    )

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
  }

  // MARK: - Auto-reconnect discovery failures

  @Test
  func `auto-reconnect service discovery failure maps to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let central = MappingTestCentralManager(delegate: nil, queue: nil)
    await sm.injectCentralManager(central)
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeAutoReconnecting(peripheral: peripheral)

    await sm.handleDidDiscoverServices(peripheral, error: bondInvalidationError)

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
    #expect(central.cancelledPeripherals == [peripheral.identifier])
    #expect(await sm.currentPhase.name == "idle")
  }

  @Test
  func `auto-reconnect characteristic discovery failure maps to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let central = MappingTestCentralManager(delegate: nil, queue: nil)
    await sm.injectCentralManager(central)
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeAutoReconnecting(peripheral: peripheral)

    let service = CBMutableService(type: CBUUID(string: BLEServiceUUID.nordicUART), primary: true)
    await sm.handleDidDiscoverCharacteristics(peripheral, service: service, error: bondInvalidationError)

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
    #expect(central.cancelledPeripherals == [peripheral.identifier])
    #expect(await sm.currentPhase.name == "idle")
  }

  @Test
  func `auto-reconnect notification subscription failure maps to authenticationFailed`() async {
    let sm = BLEStateMachine()
    let central = MappingTestCentralManager(delegate: nil, queue: nil)
    await sm.injectCentralManager(central)
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)
    let recorder = await recordDisconnections(on: sm)
    await sm.primeAutoReconnecting(peripheral: peripheral)

    let rx = makeCharacteristic(BLEServiceUUID.rxCharacteristic)
    await sm.handleDidUpdateNotificationState(peripheral, characteristic: rx, error: bondInvalidationError)

    expectSingleAuthFailure(recorder, deviceID: peripheral.identifier)
    #expect(central.cancelledPeripherals == [peripheral.identifier])
    #expect(await sm.currentPhase.name == "idle")
  }

  enum NormalFlowGATTFailure: String, CaseIterable, Sendable {
    case serviceError
    case missingService
    case characteristicError
    case missingCharacteristics
    case notNotifying
  }

  @Test(arguments: NormalFlowGATTFailure.allCases)
  func `normal-flow GATT failures cancel the peripheral before failing`(failure: NormalFlowGATTFailure) async {
    let sm = BLEStateMachine()
    let central = MappingTestCentralManager(delegate: nil, queue: nil)
    await sm.injectCentralManager(central)
    let peripheral = makeLeakedPeripheral(MappingTestPeripheral.self)

    await #expect(throws: (any Error).self) {
      try await withCheckedThrowingContinuation { continuation in
        Task {
          await sm.driveNormalFlowGATTFailure(failure, peripheral: peripheral, continuation: continuation)
        }
      }
    }

    #expect(central.cancelledPeripherals == [peripheral.identifier])
    #expect(await sm.currentPhase.name == "idle")
  }
}

// MARK: - Test doubles and seams

private final class MappingTestCentralManager: CBCentralManager, @unchecked Sendable {
  private(set) nonisolated(unsafe) var cancelledPeripherals: [UUID] = []

  override func cancelPeripheralConnection(_ peripheral: CBPeripheral) {
    cancelledPeripherals.append(peripheral.identifier)
  }
}

/// Records disconnected lifecycle events; tests await the actor callback before reading.
private final class DisconnectionRecorder: @unchecked Sendable {
  private(set) var events: [(deviceID: UUID, error: Error?)] = []

  func append(deviceID: UUID, error: Error?) {
    events.append((deviceID, error))
  }
}

/// Retains mock peripherals for the process lifetime. `CBPeripheral` has no
/// public initializer and its `-dealloc` touches internals that a runtime-
/// allocated instance never set up, so releasing one crashes; never freeing
/// them keeps the doubles usable.
private enum MappingPeripheralStore {
  nonisolated(unsafe) static var retained: [CBPeripheral] = []
}

/// A `CBPeripheral` double with a stable identity and `.disconnected` state.
private final class MappingTestPeripheral: CBPeripheral, @unchecked Sendable {
  static let uuid = UUID()
  override var identifier: UUID {
    Self.uuid
  }

  override var state: CBPeripheralState {
    .disconnected
  }
}

/// Allocates a mock peripheral without invoking `CBPeripheral`'s unavailable
/// initializer and keeps it alive so it is never deallocated.
private func makeLeakedPeripheral<T: CBPeripheral>(_ type: T.Type) -> T {
  // swiftlint:disable:next force_cast
  let peripheral = class_createInstance(type, 0) as! T
  MappingPeripheralStore.retained.append(peripheral)
  return peripheral
}

/// Actor-isolated seams that install the phases the disconnection handlers
/// switch on, then let tests drive the real handlers.
private extension BLEStateMachine {
  func injectCentralManager(_ manager: CBCentralManager) {
    centralManager = manager
  }

  func primeAutoReconnecting(peripheral: CBPeripheral) {
    phase = .autoReconnecting(peripheral: peripheral, tx: nil, rx: nil)
    phaseStartTime = Date()
  }

  func driveNormalFlowGATTFailure(
    _ failure: BLEStateMachineDisconnectionMappingTests.NormalFlowGATTFailure,
    peripheral: CBPeripheral,
    continuation: CheckedContinuation<Void, Error>
  ) {
    let service = CBMutableService(type: CBUUID(string: BLEServiceUUID.nordicUART), primary: true)
    let tx = CBMutableCharacteristic(
      type: CBUUID(string: BLEServiceUUID.txCharacteristic), properties: [.write], value: nil, permissions: [.writeable]
    )
    let rx = CBMutableCharacteristic(
      type: CBUUID(string: BLEServiceUUID.rxCharacteristic), properties: [.notify], value: nil, permissions: [.readable]
    )
    let cbError = NSError(domain: CBErrorDomain, code: CBError.connectionTimeout.rawValue)

    switch failure {
    case .serviceError:
      primeDiscoveringServices(peripheral: peripheral, continuation: continuation)
      handleDidDiscoverServices(peripheral, error: cbError)
    case .missingService:
      primeDiscoveringServices(peripheral: peripheral, continuation: continuation)
      handleDidDiscoverServices(peripheral, error: nil)
    case .characteristicError:
      primeDiscoveringCharacteristics(peripheral: peripheral, service: service, continuation: continuation)
      handleDidDiscoverCharacteristics(peripheral, service: service, error: cbError)
    case .missingCharacteristics:
      primeDiscoveringCharacteristics(peripheral: peripheral, service: service, continuation: continuation)
      handleDidDiscoverCharacteristics(peripheral, service: service, error: nil)
    case .notNotifying:
      primeSubscribingToNotifications(peripheral: peripheral, tx: tx, rx: rx, continuation: continuation)
      handleDidUpdateNotificationState(peripheral, characteristic: rx, error: nil)
    }
  }

  func primeDiscoveringServices(peripheral: CBPeripheral, continuation: CheckedContinuation<Void, Error>) {
    phase = .discoveringServices(peripheral: peripheral, continuation: continuation)
    phaseStartTime = Date()
  }

  func primeDiscoveringCharacteristics(
    peripheral: CBPeripheral,
    service: CBService,
    continuation: CheckedContinuation<Void, Error>
  ) {
    phase = .discoveringCharacteristics(peripheral: peripheral, service: service, continuation: continuation)
    phaseStartTime = Date()
  }

  func primeSubscribingToNotifications(
    peripheral: CBPeripheral,
    tx: CBCharacteristic,
    rx: CBCharacteristic,
    continuation: CheckedContinuation<Void, Error>
  ) {
    phase = .subscribingToNotifications(peripheral: peripheral, tx: tx, rx: rx, continuation: continuation)
    phaseStartTime = Date()
  }

  func primeConnected(peripheral: CBPeripheral) {
    let tx = CBMutableCharacteristic(
      type: CBUUID(string: BLEServiceUUID.txCharacteristic),
      properties: [.write],
      value: nil,
      permissions: [.writeable]
    )
    let rx = CBMutableCharacteristic(
      type: CBUUID(string: BLEServiceUUID.rxCharacteristic),
      properties: [.notify],
      value: nil,
      permissions: [.readable]
    )
    let (_, continuation) = AsyncStream.makeStream(of: Data.self)
    phase = .connected(peripheral: peripheral, tx: tx, rx: rx, dataContinuation: continuation)
    phaseStartTime = Date()
  }
}
