// MC1Services/Tests/MC1ServicesTests/Services/CorescopeServiceTests.swift
import Foundation
@testable import MC1Services
import MeshCore
import Testing

@Suite("CorescopeService")
struct CorescopeServiceTests {
  private static let base = "https://corescope.test"
  private static let channelName = "Public"
  private static let channelIndex: UInt8 = 0

  /// Canned CoreScope responses keyed by URL path, plus a log of every request.
  private final class FakeCorescope: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: Data] = [:]
    private var failing = false
    private(set) var requestedPaths: [String] = []

    func set(_ path: String, json: String) {
      lock.withLock { bodies[path] = Data(json.utf8) }
    }

    func failAll() {
      lock.withLock { failing = true }
    }

    var fetch: @Sendable (URL) async throws -> Data {
      { [self] url in
        try lock.withLock {
          requestedPaths.append(url.path)
          if failing { throw URLError(.notConnectedToInternet) }
          guard let body = bodies[url.path] else { throw URLError(.badServerResponse) }
          return body
        }
      }
    }
  }

  private struct Harness {
    let store: PersistenceStore
    let service: CorescopeService
    let fake: FakeCorescope
    let radioID: UUID
  }

  private func makeHarness(baseURL: String? = base) async throws -> Harness {
    let container = try PersistenceStore.createContainer(inMemory: true)
    let store = PersistenceStore(modelContainer: container)
    let defaults = try #require(UserDefaults(suiteName: "corescope.test.\(UUID().uuidString)"))
    if let baseURL {
      defaults.set(baseURL, forKey: CorescopeService.baseURLDefaultsKey)
    }
    let fake = FakeCorescope()
    let service = CorescopeService(
      dataStore: store,
      defaults: defaults,
      pollOffsets: [0, 0.05],
      fetch: fake.fetch
    )
    let radioID = UUID()
    _ = try await store.saveChannel(
      radioID: radioID,
      from: ChannelInfo(index: Self.channelIndex, name: Self.channelName, secret: Data(repeating: 0, count: 16))
    )
    return Harness(store: store, service: service, fake: fake, radioID: radioID)
  }

  private func saveSent(_ harness: Harness, text: String, timestamp: UInt32) async throws -> UUID {
    let id = UUID()
    try await harness.store.saveMessage(MessageDTO.testChannelMessage(
      id: id,
      radioID: harness.radioID,
      channelIndex: Self.channelIndex,
      text: text,
      timestamp: timestamp
    ))
    return id
  }

  /// Collects events for one message until a terminal state arrives.
  private func finalEvent(
    _ events: AsyncStream<CorescopeEvent>, for messageID: UUID
  ) async -> CorescopeEvent? {
    for await event in events where event.messageID == messageID {
      if event.state != .checking { return event }
    }
    return nil
  }

  @Test
  func `a message CoreScope has is marked seen with its repeat count`() async throws {
    let harness = try await makeHarness()
    harness.fake.set("/api/channels", json: #"{"channels":[{"name":"public"}]}"#)
    harness.fake.set("/api/channels/public/messages", json: """
    {"messages":[{"text":"other","sender_timestamp":1,"repeats":9},
                 {"text":"hello mesh","sender_timestamp":1700000000,"repeats":4}]}
    """)
    let id = try await saveSent(harness, text: "hello mesh", timestamp: 1_700_000_000)

    let events = harness.service.events()
    await harness.service.track(messageID: id)
    let event = await finalEvent(events, for: id)

    #expect(event?.state == .seen)
    #expect(event?.heard == 4)
    let stored = try #require(try await harness.store.fetchMessage(id: id))
    #expect(stored.corescopeStateRaw == CorescopeState.seen.rawValue)
    #expect(stored.corescopeHeard == 4)
  }

  @Test
  func `a message missing after the last poll is marked not seen`() async throws {
    let harness = try await makeHarness()
    harness.fake.set("/api/channels", json: #"{"channels":[{"name":"Public"}]}"#)
    harness.fake.set("/api/channels/Public/messages", json: #"{"messages":[]}"#)
    let id = try await saveSent(harness, text: "anyone?", timestamp: 1_700_000_100)

    let events = harness.service.events()
    await harness.service.track(messageID: id)
    let event = await finalEvent(events, for: id)

    #expect(event?.state == .notSeen)
    let stored = try #require(try await harness.store.fetchMessage(id: id))
    #expect(stored.corescopeStateRaw == CorescopeState.notSeen.rawValue)
  }

  @Test
  func `same text with a different timestamp does not match`() async throws {
    let harness = try await makeHarness()
    harness.fake.set("/api/channels", json: #"{"channels":[{"name":"Public"}]}"#)
    harness.fake.set("/api/channels/Public/messages", json: """
    {"messages":[{"text":"ping","sender_timestamp":1700000000,"repeats":2}]}
    """)
    let id = try await saveSent(harness, text: "ping", timestamp: 1_700_000_999)

    let events = harness.service.events()
    await harness.service.track(messageID: id)
    let event = await finalEvent(events, for: id)

    #expect(event?.state == .notSeen)
  }

  @Test
  func `an unreachable server is marked offline`() async throws {
    let harness = try await makeHarness()
    harness.fake.failAll()
    let id = try await saveSent(harness, text: "hello", timestamp: 1_700_000_200)

    let events = harness.service.events()
    await harness.service.track(messageID: id)
    let event = await finalEvent(events, for: id)

    #expect(event?.state == .offline)
  }

  @Test
  func `a channel CoreScope does not track leaves no chip`() async throws {
    let harness = try await makeHarness()
    harness.fake.set("/api/channels", json: #"{"channels":[{"name":"SomethingElse"}]}"#)
    let id = try await saveSent(harness, text: "hello", timestamp: 1_700_000_300)

    await harness.service.track(messageID: id)
    try await Task.sleep(for: .milliseconds(200))

    let stored = try #require(try await harness.store.fetchMessage(id: id))
    #expect(stored.corescopeStateRaw == CorescopeState.none.rawValue)
    #expect(!harness.fake.requestedPaths.contains { $0.hasSuffix("/messages") })
  }

  @Test
  func `no URL configured makes no requests`() async throws {
    let harness = try await makeHarness(baseURL: nil)
    let id = try await saveSent(harness, text: "hello", timestamp: 1_700_000_400)

    await harness.service.track(messageID: id)
    try await Task.sleep(for: .milliseconds(200))

    #expect(harness.fake.requestedPaths.isEmpty)
    let stored = try #require(try await harness.store.fetchMessage(id: id))
    #expect(stored.corescopeStateRaw == CorescopeState.none.rawValue)
  }

  @Test
  func `direct messages are not checked`() async throws {
    let harness = try await makeHarness()
    let id = UUID()
    try await harness.store.saveMessage(MessageDTO.testDirectMessage(
      id: id, radioID: harness.radioID, text: "hi"
    ))

    await harness.service.track(messageID: id)
    try await Task.sleep(for: .milliseconds(200))

    #expect(harness.fake.requestedPaths.isEmpty)
  }
}
