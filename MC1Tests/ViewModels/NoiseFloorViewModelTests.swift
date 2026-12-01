import Foundation
@testable import MC1
@testable import MC1Services
import MeshCore
import SwiftUI
import Testing
import UIKit

@Suite("NoiseFloorQuality")
struct NoiseFloorQualityTests {
  @Test
  func `excellent for noise floor <= -100`() {
    #expect(NoiseFloorQuality.from(noiseFloor: -100) == .excellent)
    #expect(NoiseFloorQuality.from(noiseFloor: -110) == .excellent)
  }

  @Test
  func `good for noise floor <= -90`() {
    #expect(NoiseFloorQuality.from(noiseFloor: -90) == .good)
    #expect(NoiseFloorQuality.from(noiseFloor: -99) == .good)
  }

  @Test
  func `fair for noise floor <= -80`() {
    #expect(NoiseFloorQuality.from(noiseFloor: -80) == .fair)
    #expect(NoiseFloorQuality.from(noiseFloor: -89) == .fair)
  }

  @Test
  func `poor for noise floor > -80`() {
    #expect(NoiseFloorQuality.from(noiseFloor: -79) == .poor)
    #expect(NoiseFloorQuality.from(noiseFloor: -60) == .poor)
  }

  @Test
  func `label returns correct strings`() {
    #expect(NoiseFloorQuality.excellent.label == "Excellent")
    #expect(NoiseFloorQuality.good.label == "Good")
    #expect(NoiseFloorQuality.fair.label == "Fair")
    #expect(NoiseFloorQuality.poor.label == "Poor")
    #expect(NoiseFloorQuality.unknown.label == "Unknown")
  }

  @Test
  func `icon returns correct SF Symbols`() {
    #expect(NoiseFloorQuality.excellent.icon == "checkmark.circle.fill")
    #expect(NoiseFloorQuality.good.icon == "circle.fill")
    #expect(NoiseFloorQuality.fair.icon == "exclamationmark.circle.fill")
    #expect(NoiseFloorQuality.poor.icon == "xmark.circle.fill")
    #expect(NoiseFloorQuality.unknown.icon == "questionmark.circle")
  }
}

@Suite("NoiseFloorViewModel")
@MainActor
struct NoiseFloorViewModelTests {
  @Test
  func `initial state is empty`() {
    let viewModel = NoiseFloorViewModel()

    #expect(viewModel.currentReading == nil)
    #expect(viewModel.readings.isEmpty)
    #expect(viewModel.errorMessage == nil)
  }

  @Test
  func `statistics returns nil when no readings`() {
    let viewModel = NoiseFloorViewModel()

    #expect(viewModel.statistics == nil)
  }

  @Test
  func `statistics calculates correctly with readings`() {
    let viewModel = NoiseFloorViewModel()
    viewModel.appendReading(NoiseFloorReading(id: UUID(), timestamp: .now, noiseFloor: -100, lastRSSI: -80, lastSNR: 5))
    viewModel.appendReading(NoiseFloorReading(id: UUID(), timestamp: .now, noiseFloor: -90, lastRSSI: -80, lastSNR: 5))
    viewModel.appendReading(NoiseFloorReading(id: UUID(), timestamp: .now, noiseFloor: -95, lastRSSI: -80, lastSNR: 5))

    let stats = viewModel.statistics
    #expect(stats?.min == -100)
    #expect(stats?.max == -90)
    #expect(stats?.average == -95.0)
  }

  @Test
  func `qualityLevel returns unknown when no reading`() {
    let viewModel = NoiseFloorViewModel()

    #expect(viewModel.qualityLevel == .unknown)
  }

  @Test
  func `qualityLevel returns correct quality for current reading`() {
    let viewModel = NoiseFloorViewModel()
    viewModel.appendReading(NoiseFloorReading(
      id: UUID(),
      timestamp: .now,
      noiseFloor: -105,
      lastRSSI: -80,
      lastSNR: 5
    ))

    #expect(viewModel.qualityLevel == .excellent)
  }

  @Test
  func `appendReading adds to readings and updates current`() {
    let viewModel = NoiseFloorViewModel()
    let reading = NoiseFloorReading(
      id: UUID(),
      timestamp: .now,
      noiseFloor: -95,
      lastRSSI: -80,
      lastSNR: 5
    )

    viewModel.appendReading(reading)

    #expect(viewModel.readings.count == 1)
    #expect(viewModel.currentReading?.noiseFloor == -95)
  }

  @Test
  func `appendReading respects maxReadings limit`() {
    let viewModel = NoiseFloorViewModel()

    for i in 0..<250 {
      let reading = NoiseFloorReading(
        id: UUID(),
        timestamp: .now,
        noiseFloor: Int16(-100 + i),
        lastRSSI: -80,
        lastSNR: 5
      )
      viewModel.appendReading(reading)
    }

    #expect(viewModel.readings.count == 200)
  }

  @Test
  func `appendReading invalidates cached statistics`() {
    let viewModel = NoiseFloorViewModel()
    viewModel.appendReading(NoiseFloorReading(id: UUID(), timestamp: .now, noiseFloor: -100, lastRSSI: -80, lastSNR: 5))

    let stats1 = viewModel.statistics
    #expect(stats1?.min == -100)
    #expect(stats1?.max == -100)

    viewModel.appendReading(NoiseFloorReading(id: UUID(), timestamp: .now, noiseFloor: -90, lastRSSI: -80, lastSNR: 5))

    let stats2 = viewModel.statistics
    #expect(stats2?.min == -100)
    #expect(stats2?.max == -90)
  }

  @Test
  func `runPolling records readings, keeps chart origin across restart, and stops on cancel`() async throws {
    let radio = ConnectionTestRadioTransport()
    await radio.setResponsePackets(for: .getStats, packets: [makeRadioStatsPacket()])
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    defer { Task { await session.stop() } }

    let viewModel = NoiseFloorViewModel()
    viewModel.configure(session: { session })

    let firstRun = Task { await viewModel.runPolling() }
    try await waitUntil(timeout: .seconds(2), "first stats read should complete") {
      viewModel.readings.count >= 1
    }
    let origin = try #require(viewModel.chartStartTime)
    firstRun.cancel()
    await firstRun.value

    let readsAfterCancel = viewModel.radioStatsReadCountForTesting
    try await Task.sleep(for: .milliseconds(1600))
    #expect(viewModel.radioStatsReadCountForTesting == readsAfterCancel)
    #expect(viewModel.chartStartTime == origin)

    let secondRun = Task { await viewModel.runPolling() }
    try await waitUntil(timeout: .seconds(2), "second stats read should complete") {
      viewModel.radioStatsReadCountForTesting > readsAfterCancel
    }
    secondRun.cancel()
    await secondRun.value

    #expect(viewModel.chartStartTime == origin)
    #expect(viewModel.chartDomain == 0...NoiseFloorViewModel.chartWindowSeconds)
  }

  @Test
  func `chart domain rolls after the visible window`() async throws {
    let viewModel = NoiseFloorViewModel()
    viewModel.configure(session: { nil })

    let task = Task { await viewModel.runPolling() }
    try await waitUntil(timeout: .seconds(1), "chart origin should initialize") {
      viewModel.chartStartTime != nil
    }
    let origin = try #require(viewModel.chartStartTime)
    task.cancel()
    await task.value

    viewModel.appendReading(NoiseFloorReading(
      id: UUID(),
      timestamp: origin.addingTimeInterval(400),
      noiseFloor: -92,
      lastRSSI: -80,
      lastSNR: 5
    ))

    #expect(viewModel.chartDomain == 100...400)
  }

  @Test
  func `cancelling runPolling mid-request leaves errorMessage nil`() async throws {
    let clock = TestClock()
    let radio = ConnectionTestRadioTransport()
    await radio.setResponsePackets(for: .getStats, packets: [])
    let session = MeshCoreSession(transport: radio, clock: clock)
    try await session.start()

    let viewModel = NoiseFloorViewModel()
    viewModel.configure(session: { session })

    let pollingTask = Task { await viewModel.runPolling() }
    try await waitUntil(timeout: .seconds(2), "getStatsRadio should park on session clock") {
      clock.sleeperCount >= 1
    }

    pollingTask.cancel()
    await pollingTask.value
    await session.stop()

    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.readings.isEmpty)
  }
}

private func makeRadioStatsPacket(
  noiseFloor: Int16 = -105,
  lastRSSI: Int8 = -82,
  lastSNRQuarterDB: Int8 = 20
) -> Data {
  var packet = Data([ResponseCode.stats.rawValue, StatsType.radio.rawValue])
  var littleEndianNoiseFloor = noiseFloor.littleEndian
  withUnsafeBytes(of: &littleEndianNoiseFloor) { packet.append(contentsOf: $0) }
  packet.append(UInt8(bitPattern: lastRSSI))
  packet.append(UInt8(bitPattern: lastSNRQuarterDB))
  packet.append(contentsOf: Data(repeating: 0, count: 8))
  return packet
}

@Observable
@MainActor
private final class NoiseFloorHostModel {
  var scenePhase: ScenePhase = .active
}

@Suite("NoiseFloorView Lifecycle", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct NoiseFloorViewLifecycleTests {
  private struct HostView: View {
    let appState: AppState
    let model: NoiseFloorHostModel

    var body: some View {
      NoiseFloorView()
        .environment(\.appState, appState)
        .environment(\.scenePhase, model.scenePhase)
    }
  }

  @Test
  func `polling stops while inactive and resumes when active`() async throws {
    let appState = AppState()
    defer { appState.shutdown() }

    let radioID = UUID()
    let radio = ConnectionTestRadioTransport()
    await radio.setResponsePackets(for: .getStats, packets: [makeRadioStatsPacket()])
    let session = MeshCoreSession(transport: radio)
    try await session.start()
    defer { Task { await session.stop() } }

    let services = ServiceContainer(
      session: session,
      dataStore: appState.connectionManager.persistenceStore,
      radioID: radioID
    )
    appState.connectionManager.setTestState(connectionState: .ready, services: services, session: session)
    appState.navigation.selectedTab = AppTab.tools.rawValue
    appState.navigation.selectedTool = .noiseFloor

    let model = NoiseFloorHostModel()
    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844),
      root: HostView(appState: appState, model: model)
    )
    defer { host.close() }

    let statsCommand = PacketBuilder.getStatsRadio()
    func statsRequestCount() async -> Int {
      await radio.sentData.count { $0 == statsCommand }
    }

    try await waitUntil(timeout: .seconds(2), "active NoiseFloorView should request stats") {
      await statsRequestCount() >= 1
    }

    model.scenePhase = .inactive
    host.layout()
    try await Task.sleep(for: .milliseconds(100))
    let countWhileInactive = await statsRequestCount()
    try await Task.sleep(for: .milliseconds(1700))
    #expect(await statsRequestCount() == countWhileInactive)

    model.scenePhase = .active
    host.layout()
    try await waitUntil(timeout: .seconds(2), "returning to active should resume stats polling") {
      await statsRequestCount() > countWhileInactive
    }
  }
}
