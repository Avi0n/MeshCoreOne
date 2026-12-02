import CoreLocation
import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import Testing

@MainActor
@Suite("LiveMapViewModel")
struct LiveMapViewModelTests {
  private final class Clock {
    var date = Date(timeIntervalSince1970: 1_000_000)

    func advance(_ seconds: TimeInterval) {
      date = date.addingTimeInterval(seconds)
    }
  }

  /// A provider's backing value, changed by the test after the provider is captured.
  private final class Box<Value> {
    var value: Value

    init(_ value: Value) {
      self.value = value
    }
  }

  /// A fetch that waits until the test releases it.
  @MainActor
  private final class HangingIndexFetch {
    private(set) var started: [UUID] = []
    private var waiting: [(radioID: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    var nodes: [UUID: [ContactDTO]] = [:]

    func fetch(_ radioID: UUID) async -> (contacts: [ContactDTO], discovered: [DiscoveredNodeDTO]) {
      started.append(radioID)
      await withCheckedContinuation { waiting.append((radioID, $0)) }
      return (nodes[radioID] ?? [], [])
    }

    /// Resumes every fetch waiting for `radioID`.
    func release(_ radioID: UUID) {
      let released = waiting.filter { $0.radioID == radioID }
      waiting.removeAll { $0.radioID == radioID }
      released.forEach { $0.continuation.resume() }
    }
  }

  private let radioID = UUID()
  private let located = LiveMapFixtures.contact(0x10, 0x01, "A", latitude: 40.0)

  private func makeViewModel(
    clock: Clock = Clock(),
    contacts: @escaping @MainActor () -> [ContactDTO] = { [] },
    location: @escaping @MainActor () -> CLLocationCoordinate2D? = { LiveMapFixtures.coordinate(40.5) }
  ) -> LiveMapViewModel {
    let viewModel = LiveMapViewModel(now: { clock.date })
    viewModel.configure(
      rxLogService: { nil },
      dataStore: { nil },
      radioID: { [radioID] in radioID },
      radioLocation: location
    )
    viewModel.fetchIndexNodesForTesting = { _ in (contacts(), []) }
    return viewModel
  }

  // MARK: - Pause and Grouping

  @Test
  func `pause holds new arrivals until resume`() {
    let viewModel = makeViewModel()
    viewModel.togglePause()

    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x10]))
    #expect(viewModel.arrivals.isEmpty)
    #expect(viewModel.pendingArrivals.count == 1)

    viewModel.togglePause()
    #expect(viewModel.arrivals.count == 1)
    #expect(viewModel.pendingArrivals.isEmpty)
  }

  @Test
  func `resuming with an overflowing pending batch keeps order, selected arrivals, and selected routes`() {
    let viewModel = makeViewModel()
    let unselectedOld = LiveMapFixtures.floodEntry(path: [0x10], payload: Data([0x01]))
    let selectedOld = LiveMapFixtures.floodEntry(path: [0x10], payload: Data([0x02]))
    viewModel.receive(unselectedOld)
    viewModel.receive(selectedOld)
    viewModel.selectedPacketHash = selectedOld.packetHash
    _ = viewModel.route(for: unselectedOld)
    _ = viewModel.route(for: selectedOld)
    #expect(viewModel.routeCacheCountForTesting == 2)

    for value in 0..<(LiveMapViewModel.maxArrivals - 2) {
      viewModel.receive(
        LiveMapFixtures.floodEntry(path: [], payload: Data([0x03, UInt8(value % 256), UInt8(value / 256)]))
      )
    }
    #expect(viewModel.arrivals.count == LiveMapViewModel.maxArrivals)
    #expect(viewModel.routeCacheCountForTesting == LiveMapViewModel.maxArrivals)

    viewModel.togglePause()
    let firstPendingSelected = LiveMapFixtures.floodEntry(path: [0x20], payload: Data([0x02]))
    let filler1 = LiveMapFixtures.floodEntry(path: [], payload: Data([0x04, 0x01]))
    let filler2 = LiveMapFixtures.floodEntry(path: [], payload: Data([0x04, 0x02]))
    let secondPendingSelected = LiveMapFixtures.floodEntry(path: [0x30], payload: Data([0x02]))
    let newestPending = LiveMapFixtures.floodEntry(path: [], payload: Data([0x04, 0x03]))
    for pending in [firstPendingSelected, filler1, filler2, secondPendingSelected, newestPending] {
      viewModel.receive(pending)
    }

    viewModel.togglePause()

    #expect(viewModel.pendingArrivals.isEmpty)
    #expect(viewModel.arrivals.count == LiveMapViewModel.maxArrivals)
    #expect(viewModel.arrivals.prefix(5).map(\.id) == [
      newestPending.id,
      secondPendingSelected.id,
      filler2.id,
      filler1.id,
      firstPendingSelected.id
    ])
    #expect(!viewModel.arrivals.contains { $0.id == unselectedOld.id || $0.id == selectedOld.id })
    let expectedCacheCount = LiveMapViewModel.maxArrivals - 4
    #expect(viewModel.routeCacheCountForTesting == expectedCacheCount)
    _ = viewModel.route(for: selectedOld)
    #expect(viewModel.routeCacheCountForTesting == expectedCacheCount)
    _ = viewModel.route(for: unselectedOld)
    #expect(viewModel.routeCacheCountForTesting == expectedCacheCount + 1)
    #expect(viewModel.selectedArrivals.map(\.id) == [
      selectedOld.id,
      firstPendingSelected.id,
      secondPendingSelected.id
    ])
  }

  @Test
  func `repeats of one packet form one row and selecting it highlights both routes`() async {
    let second = LiveMapFixtures.contact(0x20, 0x01, "B", latitude: 40.2)
    let viewModel = makeViewModel(contacts: { [located, second] })
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    let payload = Data([0xAB, 0xCD])

    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x10], payload: payload))
    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x20], payload: payload))

    #expect(viewModel.packets.count == 1)
    #expect(viewModel.packets.first?.repeatCount == 2)
    viewModel.selectedPacketHash = viewModel.packets.first?.packetHash
    #expect(viewModel.selectedArrivals.count == 2)
    #expect(viewModel.selectedRoutes.map { $0.hops.first?.name } == ["A", "B"])
  }

  @Test
  func `the selection snapshot survives the cap`() {
    let viewModel = makeViewModel()
    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x10], payload: Data([0x01])))
    let hash = viewModel.arrivals[0].packetHash
    viewModel.selectedPacketHash = hash

    for value in 0..<LiveMapViewModel.maxArrivals {
      viewModel.receive(LiveMapFixtures.floodEntry(path: [], payload: Data([0x02, UInt8(value % 256), UInt8(value / 256)])))
    }

    #expect(!viewModel.arrivals.contains { $0.packetHash == hash })
    #expect(viewModel.selectedArrivals.map(\.packetHash) == [hash])
  }

  @Test
  func `hidden types leave the feed and do not animate`() {
    let viewModel = makeViewModel()
    viewModel.setHidden(true, for: .advert)

    viewModel.receive(LiveMapFixtures.entry(routeType: .flood, payloadType: .advert, path: [], payload: Data([0x01])))
    viewModel.receive(LiveMapFixtures.floodEntry(path: [], payload: Data([0x02])))

    #expect(viewModel.packets.map(\.representative.payloadType) == [.groupText])
    #expect(viewModel.scheduler.animations.map(\.payloadType) == [.groupText])
  }

  // MARK: - Service Change

  @Test
  func `a service change resets replay, selection, animations, and routes`() async throws {
    let servicesA = try await ServiceContainer.forTesting(session: MeshCoreSession(transport: MockTransport()))
    let servicesB = try await ServiceContainer.forTesting(session: MeshCoreSession(transport: MockTransport()))
    let serviceA = servicesA.rxLogService
    await serviceA.startEventMonitoring(radioID: UUID())
    defer { Task { await serviceA.stopEventMonitoring() } }

    let current = Box<RxLogService?>(serviceA)
    let viewModel = LiveMapViewModel()
    viewModel.configure(
      rxLogService: { current.value },
      dataStore: { nil },
      radioID: { [radioID] in radioID },
      radioLocation: { LiveMapFixtures.coordinate(40.5) }
    )
    await viewModel.subscribe()

    let packet = ParsedRxLogData(
      snr: nil, rssi: nil, rawPayload: Data([0x11]), routeType: .flood, payloadType: .unknown,
      payloadVersion: 0, payloadTypeBits: 0, transportCode: nil,
      pathLength: 0, pathNodes: [], packetPayload: Data([0x11])
    )
    await serviceA.process(packet)
    try await waitUntil(timeout: .seconds(1), "arrival from service A") { !viewModel.arrivals.isEmpty }
    viewModel.selectedPacketHash = viewModel.arrivals[0].packetHash
    viewModel.enterReplay()
    _ = viewModel.route(for: viewModel.arrivals[0])
    #expect(viewModel.mode.isReplay)
    #expect(viewModel.routeCacheCountForTesting > 0)

    current.value = servicesB.rxLogService
    await viewModel.subscribe()

    #expect(viewModel.mode == .live)
    #expect(viewModel.selectedPacketHash == nil)
    #expect(viewModel.selectedArrivals.isEmpty)
    #expect(viewModel.scheduler.animations.isEmpty)
    #expect(!viewModel.scheduler.hasTrails)
    #expect(viewModel.routeCacheCountForTesting == 0)
    #expect(viewModel.arrivals.isEmpty)
    viewModel.unsubscribe()
  }

  @Test
  func `a disconnect leaves the view model idle`() async {
    let viewModel = makeViewModel()
    viewModel.receive(LiveMapFixtures.floodEntry(path: []))

    await viewModel.subscribe()

    #expect(viewModel.arrivals.isEmpty)
    #expect(viewModel.mode == .live)
    #expect(viewModel.scheduler.animations.isEmpty)
    #expect(!viewModel.scheduler.hasTrails)
  }

  // MARK: - Index Key

  @Test
  func `a contacts bump rebuilds the index once and the next route places the new repeater`() async {
    let contacts = Box<[ContactDTO]>([])
    var fetches = 0
    let viewModel = makeViewModel()
    viewModel.fetchIndexNodesForTesting = { _ in
      fetches += 1
      return (contacts.value, [])
    }
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    let entry = LiveMapFixtures.floodEntry(path: [0x10])
    #expect(viewModel.route(for: entry).hops.first?.coordinate == nil)

    contacts.value = [located]
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 1))

    #expect(fetches == 2)
    #expect(viewModel.route(for: entry).hops.first?.name == "A")
  }

  @Test
  func `three bumps during a build install the newest key's index`() async throws {
    let hang = HangingIndexFetch()
    let viewModel = makeViewModel()
    viewModel.fetchIndexNodesForTesting = { await hang.fetch($0) }

    let first = Task { await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0)) }
    try await waitUntil(timeout: .seconds(1), "first build starts") { hang.started.count == 1 }
    hang.release(radioID)
    await first.value

    let builds = (1...3).map { version in
      Task { await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: version)) }
    }
    try await waitUntil(timeout: .seconds(1), "bumped builds start") { hang.started.count == 4 }
    hang.nodes[radioID] = [located]
    hang.release(radioID)
    for build in builds {
      await build.value
    }

    #expect(viewModel.indexVersion == 2)
    #expect(viewModel.route(for: LiveMapFixtures.floodEntry(path: [0x10])).hops.first?.name == "A")
  }

  @Test
  func `a radio switch during a build never installs the previous radio's nodes`() async throws {
    let radioA = UUID()
    let radioB = UUID()
    let hang = HangingIndexFetch()
    hang.nodes[radioA] = [located]
    let viewModel = makeViewModel()
    viewModel.fetchIndexNodesForTesting = { await hang.fetch($0) }

    let buildA = Task { await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioA, contactsVersion: 0)) }
    try await waitUntil(timeout: .seconds(1), "radio A build starts") { hang.started == [radioA] }
    let buildB = Task { await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioB, contactsVersion: 0)) }
    try await waitUntil(timeout: .seconds(1), "radio B build starts") { hang.started == [radioA, radioB] }
    hang.release(radioB)
    await buildB.value
    hang.release(radioA)
    await buildA.value

    #expect(viewModel.indexRadioID == radioB)
    #expect(viewModel.route(for: LiveMapFixtures.floodEntry(path: [0x10])).hops.first?.coordinate == nil)
  }

  @Test
  func `a cancelled index build does not install stale nodes or latch framing`() async throws {
    let hang = HangingIndexFetch()
    hang.nodes[radioID] = [located]
    let viewModel = makeViewModel()
    viewModel.fetchIndexNodesForTesting = { await hang.fetch($0) }

    let cancelledBuild = Task {
      await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    }
    try await waitUntil(timeout: .seconds(1), "cancelled build starts") { hang.started == [radioID] }
    cancelledBuild.cancel()
    hang.release(radioID)
    await cancelledBuild.value

    #expect(viewModel.indexRadioID == nil)
    #expect(viewModel.nodeIndex.repeaterPins.isEmpty)
    #expect(viewModel.cameraRegionVersion == 0)

    viewModel.fetchIndexNodesForTesting = { _ in ([located], []) }
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 1))

    #expect(viewModel.indexRadioID == radioID)
    #expect(viewModel.nodeIndex.repeaterPins.count == 1)
    #expect(viewModel.cameraRegionVersion == 1)
  }

  // MARK: - Route Cache

  @Test
  func `a radio fix re-resolves a cached route and small phone movement does not`() async {
    let location = Box<CLLocationCoordinate2D?>(nil)
    let viewModel = makeViewModel(contacts: { [located] }, location: { location.value })
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    let entry = LiveMapFixtures.floodEntry(path: [0x10])

    let unanchored = viewModel.route(for: entry)
    #expect(unanchored.arrival == nil)
    #expect(unanchored.segments.isEmpty)

    location.value = LiveMapFixtures.coordinate(40.5)
    let anchored = viewModel.route(for: entry)
    #expect(anchored.arrival?.latitude == 40.5)
    #expect(anchored.segments.map(\.kind) == [.heard])

    location.value = LiveMapFixtures.coordinate(40.5001)
    #expect(viewModel.route(for: entry).arrival?.latitude == 40.5)
    #expect(viewModel.displayRadioLocation(for: location.value)?.latitude == 40.5)

    location.value = LiveMapFixtures.coordinate(40.51)
    #expect(viewModel.displayRadioLocation(for: location.value)?.latitude == 40.51)

    location.value = nil
    #expect(viewModel.displayRadioLocation(for: location.value) == nil)
  }

  @Test
  func `trailLines map segment styles, colors, highlights, filters, and expiry`() {
    let origin = LiveMapFixtures.coordinate(40.0)
    let hop = LiveMapFixtures.coordinate(40.1)
    let radio = LiveMapFixtures.coordinate(40.3)
    let solidRoute = LiveMapRoute(
      origin: nil,
      hops: [],
      arrival: radio,
      segments: [
        LiveMapRoute.Segment(kind: .travelled, from: origin, to: hop, isUncertain: false, fromHopIndex: nil, toHopIndex: 0),
        LiveMapRoute.Segment(kind: .heard, from: hop, to: radio, isUncertain: true, fromHopIndex: 0, toHopIndex: nil),
      ]
    )
    let otherOrigin = LiveMapFixtures.coordinate(41.0)
    let otherRoute = LiveMapRoute(
      origin: LiveMapRoute.Origin(name: "Other", coordinate: otherOrigin, confidence: .exact),
      hops: [],
      arrival: radio,
      segments: [
        LiveMapRoute.Segment(kind: .heard, from: otherOrigin, to: radio, isUncertain: false, fromHopIndex: nil, toHopIndex: nil),
      ]
    )
    let hiddenRoute = LiveMapRoute(
      origin: LiveMapRoute.Origin(name: "Hidden", coordinate: otherOrigin, confidence: .exact),
      hops: [],
      arrival: radio,
      segments: [
        LiveMapRoute.Segment(kind: .heard, from: otherOrigin, to: radio, isUncertain: false, fromHopIndex: nil, toHopIndex: nil),
      ]
    )
    let now = Date(timeIntervalSince1970: 1_000_000)
    let halfLife = now.addingTimeInterval(-LiveMapAnimationScheduler.trailLifetime / 2)
    let expired = now.addingTimeInterval(-LiveMapAnimationScheduler.trailLifetime)
    let trails = [
      LiveMapAnimationScheduler.Trail(route: solidRoute, packetHash: "p1", payloadType: .advert, lastSeen: halfLife),
      LiveMapAnimationScheduler.Trail(route: otherRoute, packetHash: "p2", payloadType: .groupText, lastSeen: now),
      LiveMapAnimationScheduler.Trail(route: hiddenRoute, packetHash: "p3", payloadType: .trace, lastSeen: now),
      LiveMapAnimationScheduler.Trail(route: otherRoute, packetHash: "p4", payloadType: .ack, lastSeen: expired),
    ]

    let lines = LiveMapMapCanvas.trailLines(
      trails: trails,
      hiddenTypes: [.trace],
      highlighted: [LiveMapAnimationScheduler.RouteSignature(solidRoute)],
      at: now,
      isDarkMode: false,
      highContrast: false
    )

    #expect(lines.count == 3)
    #expect(LiveMapMapCanvas.packetHash(fromTrailLineID: lines[0].id) == "p2")
    #expect(LiveMapMapCanvas.packetHash(fromTrailLineID: lines[1].id) == "p1")
    #expect(LiveMapMapCanvas.packetHash(fromTrailLineID: lines[2].id) == "p1")
    #expect(lines[0].color == PayloadType.groupText.liveMapUIColor(isDarkMode: false, highContrast: false))
    #expect(lines[1].style == .liveTrailSolid)
    #expect(lines[2].style == .liveTrailDashed)
    #expect(lines[1].color == PayloadType.advert.liveMapUIColor(isDarkMode: false, highContrast: false))
    #expect(lines[1].opacity > lines[0].opacity)
    #expect(lines[0].opacity > 0)
  }

  // MARK: - Crossing Driver

  @Test
  func `the driver forwards each crossing once`() async {
    let clock = Clock()
    let viewModel = makeViewModel(clock: clock, contacts: { [located] })
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    var forwarded: [LiveMapAnimationScheduler.Crossing] = []
    var inFlight: [Int] = []
    var locations: [CLLocationCoordinate2D?] = []
    viewModel.crossingHandler = { crossings, packetsInFlight, radioLocation in
      forwarded += crossings
      inFlight.append(packetsInFlight)
      locations.append(radioLocation)
    }

    viewModel.tick(at: clock.date.addingTimeInterval(-0.001))
    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x10]))
    for _ in 0..<100 {
      clock.advance(0.05)
      viewModel.tick(at: clock.date)
    }

    #expect(forwarded.map(\.kind) == [.hop(index: 0, confidence: .exact), .arrival])
    #expect(inFlight.first == 1)
    #expect(locations.allSatisfy { $0?.latitude == 40.5 })
  }

  @Test
  func `crossings passed while the driver was stopped stay silent`() async {
    let clock = Clock()
    let viewModel = makeViewModel(clock: clock, contacts: { [located] })
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    var forwarded: [LiveMapAnimationScheduler.Crossing] = []
    viewModel.crossingHandler = { crossings, _, _ in forwarded += crossings }

    viewModel.tick(at: clock.date.addingTimeInterval(-0.001))
    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x10]))
    clock.advance(60)
    viewModel.tick(at: clock.date)
    clock.advance(0.05)
    viewModel.tick(at: clock.date)

    #expect(forwarded.isEmpty)
  }
}
