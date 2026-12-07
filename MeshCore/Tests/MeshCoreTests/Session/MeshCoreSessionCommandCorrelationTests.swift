// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
@testable import MeshCore
import MeshCoreTestSupport
import os
import Testing

@Suite("MeshCoreSession command correlation")
struct MeshCoreSessionCommandCorrelationTests {
  @Test(arguments: [false, true])
  func `stopped session cannot reboot or pipeline channels over a surviving shared transport`(pipeline: Bool) async throws {
    let transport = MockTransport()
    await transport.setSupportsWriteWithoutResponse(true)
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        channelPipelineIdleTimeout: 0.05,
        channelPipelineHardTimeout: 0.1,
        channelPipelinePostDrainGrace: 0
      )
    )
    try await startSession(session, transport: transport)
    await session.stop(disconnectTransport: false)
    let sentBefore = await transport.sentData

    await #expect(throws: CancellationError.self) {
      if pipeline {
        _ = try await session.getChannels(indices: [0, 1])
      } else {
        try await session.reboot()
      }
    }
    #expect(await transport.sentData == sentBefore)
    #expect(await transport.isConnected)
    await transport.disconnect()
  }

  @Test
  func `stopped session cannot fetch contacts over a surviving shared transport`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        contactStreamInactivityTimeout: 0.05,
        contactStreamHardTimeout: 0.1
      )
    )
    try await startSession(session, transport: transport)
    await session.stop(disconnectTransport: false)
    let sentBefore = await transport.sentData

    await #expect(throws: CancellationError.self) {
      _ = try await session.getContacts()
    }
    #expect(await transport.sentData == sentBefore)
    #expect(await transport.isConnected)
    await transport.disconnect()
  }

  @Test
  func `simple commands serialize concurrent OK/ERROR waits`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let first = Task {
      try await session.factoryReset()
    }
    let second = Task {
      try await session.sendAdvertisement(flood: true)
    }

    try await waitUntil("first command should be sent") {
      await transport.sentData.count == 2
    }

    try await waitUntil("the next command should wait on the serializer") {
      await session.requestResponseSerializer.waiterCountForTest == 1
    }
    #expect(await transport.sentData.count == 2)

    await transport.simulateOK()

    try await waitUntil("second command should wait for the first command to complete") {
      await transport.sentData.count == 3
    }

    await transport.simulateOK()

    try await first.value
    try await second.value
    await session.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func `simple commands ignore OK responses with payloads`() async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: commandTimeout, clientIdentifier: "MCTst"),
      clock: clock
    )

    try await startSession(session, transport: transport)
    try #require(clock.sleeperCount == 0)

    let resetTask = Task {
      try await session.factoryReset()
    }

    try await waitUntil("factoryReset should be sent") {
      await transport.sentData.count == 2
    }
    try await expireAfterIgnoredPayloadOK(session: session, transport: transport, clock: clock)

    let error = await #expect(throws: MeshCoreError.self) {
      try await resetTask.value
    }
    guard case .timeout? = error else {
      Issue.record("Expected timeout after unrelated OK payload, got \(String(describing: error))")
      await session.stop()
      return
    }

    await session.stop()
  }

  @Test
  func `simple commands still fail on device errors`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let commandTask = Task {
      try await session.setAutoAddConfig(AutoAddConfig(bitmask: 0x1E, maxHops: 2))
    }

    try await waitUntil("setAutoAddConfig should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 42)

    let error = await #expect(throws: MeshCoreError.self) {
      try await commandTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 42)

    await session.stop()
  }

  @Test
  func `session start ignores unrelated errors until selfInfo arrives`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    let startTask = Task {
      try await session.start()
    }

    try await waitUntil("transport should send appStart before session starts") {
      await transport.sentData.count == 1
    }

    await transport.simulateError(code: 99)
    await transport.simulateReceive(makeSelfInfoPacket())

    try await startTask.value
    #expect(await session.currentSelfInfo?.name == "Test")
    await session.stop()
  }

  @Test
  func `getBattery ignores unrelated errors while waiting for a battery response`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let batteryTask = Task {
      try await session.getBattery()
    }

    try await waitUntil("getBattery should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 10)
    await transport.simulateReceive(makeBatteryPacket(level: 4018))

    let battery = try await batteryTask.value
    #expect(battery.level == 4018)
    await session.stop()
  }

  enum ErrorPropagatingQuery: String, CaseIterable, Sendable {
    case getRepeatFreq
    case getAutoAddConfig
    case getSelfTelemetry
    case getStatsCore
    case getStatsRadio
    case getStatsPackets
    case exportContact

    func invoke(on session: MeshCoreSession) async throws {
      switch self {
      case .getRepeatFreq: _ = try await session.getRepeatFreq()
      case .getAutoAddConfig: _ = try await session.getAutoAddConfig()
      case .getSelfTelemetry: _ = try await session.getSelfTelemetry()
      case .getStatsCore: _ = try await session.getStatsCore()
      case .getStatsRadio: _ = try await session.getStatsRadio()
      case .getStatsPackets: _ = try await session.getStatsPackets()
      case .exportContact: _ = try await session.exportContact(publicKey: nil)
      }
    }
  }

  @Test(arguments: ErrorPropagatingQuery.allCases)
  func `device queries fail fast on matching device error`(query: ErrorPropagatingQuery) async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: commandTimeout, clientIdentifier: "MCTst"),
      clock: clock
    )

    try await startSession(session, transport: transport)

    let task = Task {
      try await query.invoke(on: session)
    }

    try await waitUntil("query should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 42)

    let error = await #expect(throws: MeshCoreError.self) {
      try await task.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 42)
    await session.stop()
  }

  @Test
  func `getSelfTelemetry ignores telemetry for other nodes`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let telemetryTask = Task {
      try await session.getSelfTelemetry()
    }

    try await waitUntil("getSelfTelemetry should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(
      makeTelemetryPacket(
        publicKeyPrefix: Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]),
        lppPayload: Data([0x01, 0x67, 0x00, 0xFA])
      )
    )
    await transport.simulateReceive(
      makeTelemetryPacket(
        publicKeyPrefix: Data(repeating: 0x01, count: 6),
        lppPayload: Data([0x01, 0x67, 0x00, 0xF0])
      )
    )

    let response = try await telemetryTask.value
    #expect(response.publicKeyPrefix == Data(repeating: 0x01, count: 6))
    await session.stop()
  }

  @Test
  func `getChannel ignores responses for other channel indexes`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let channelTask = Task {
      try await session.getChannel(index: 3)
    }

    try await waitUntil("getChannel should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(
      makeChannelInfoPacket(index: 9, name: "Wrong", secret: Data(repeating: 0xAA, count: 16))
    )
    await transport.simulateReceive(
      makeChannelInfoPacket(index: 3, name: "Right", secret: Data(repeating: 0xBB, count: 16))
    )

    let channel = try await channelTask.value
    #expect(channel.index == 3)
    #expect(channel.name == "Right")
    await session.stop()
  }

  @Test
  func `getContacts succeeds when slow stream keeps making progress`() async throws {
    let transport = MockTransport()
    // Inactivity timeout sits well above the 70ms send cadence so a slow
    // runner that overshoots a sleep can't trip it mid-stream.
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        contactStreamInactivityTimeout: 1.0,
        contactStreamHardTimeout: 10.0
      )
    )

    try await startSession(session, transport: transport)

    let contactsTask = Task {
      try await session.getContacts()
    }

    try await waitUntil("getContacts should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(makeContactsStartPacket(count: 3))
    for index in 0..<3 {
      try await Task.sleep(for: .milliseconds(70))
      await transport.simulateReceive(
        makeContactPacket(publicKey: Data(repeating: UInt8(index + 1), count: 32), name: "Node \(index)")
      )
    }
    try await Task.sleep(for: .milliseconds(70))
    await transport.simulateReceive(makeContactsEndPacket(lastModified: 1_704_067_200))

    let contacts = try await contactsTask.value
    #expect(contacts.count == 3)
    await session.stop()
  }

  @Test
  func `getContactsReportingTotal surfaces the contactsStart total, not the received count`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        contactStreamInactivityTimeout: 1.0,
        contactStreamHardTimeout: 10.0
      )
    )

    try await startSession(session, transport: transport)

    let fetchTask = Task {
      try await session.getContactsReportingTotal()
    }

    try await waitUntil("getContacts should be sent") {
      await transport.sentData.count == 2
    }

    // Header reports 3, but the stream carries only 2 contacts before end. The
    // reported total must be the header value so the prune caller can detect the
    // truncation.
    await transport.simulateReceive(makeContactsStartPacket(count: 3))
    for index in 0..<2 {
      await transport.simulateReceive(
        makeContactPacket(publicKey: Data(repeating: UInt8(index + 1), count: 32), name: "Node \(index)")
      )
    }
    await transport.simulateReceive(makeContactsEndPacket(lastModified: 1_704_067_200))

    let result = try await fetchTask.value
    #expect(result.contacts.count == 2)
    #expect(result.reportedTotal == 3)
    await session.stop()
  }

  @Test
  func `getContactsReportingTotal returns a nil total when contactsStart never arrives`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        contactStreamInactivityTimeout: 1.0,
        contactStreamHardTimeout: 10.0
      )
    )

    try await startSession(session, transport: transport)

    let fetchTask = Task {
      try await session.getContactsReportingTotal()
    }

    try await waitUntil("getContacts should be sent") {
      await transport.sentData.count == 2
    }

    // Contacts and end arrive with no start header. The total stays unknown so a
    // prune caller cannot mistake this stream for a complete snapshot.
    for index in 0..<2 {
      await transport.simulateReceive(
        makeContactPacket(publicKey: Data(repeating: UInt8(index + 1), count: 32), name: "Node \(index)")
      )
    }
    await transport.simulateReceive(makeContactsEndPacket(lastModified: 1_704_067_200))

    let result = try await fetchTask.value
    #expect(result.contacts.count == 2)
    #expect(result.reportedTotal == nil)
    await session.stop()
  }

  @Test
  func `getContacts times out after inactivity before contactsEnd`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        contactStreamInactivityTimeout: 0.08,
        contactStreamHardTimeout: 1.0
      )
    )

    try await startSession(session, transport: transport)

    let contactsTask = Task {
      try await session.getContacts()
    }

    try await waitUntil("getContacts should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(makeContactsStartPacket(count: 1))

    let error = await #expect(throws: MeshCoreError.self) {
      try await contactsTask.value
    }
    guard case .timeout? = error else {
      Issue.record("Expected timeout after contact stream inactivity, got \(String(describing: error))")
      await session.stop()
      return
    }

    await session.stop()
  }

  @Test
  func `getContact ignores responses for other public keys`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let requestedKey = Data(repeating: 0x11, count: 32)
    let contactTask = Task {
      try await session.getContact(publicKey: requestedKey)
    }

    try await waitUntil("getContact should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(
      makeContactPacket(publicKey: Data(repeating: 0x22, count: 32), name: "Wrong")
    )
    await transport.simulateReceive(
      makeContactPacket(publicKey: requestedKey, name: "Right")
    )

    let contact = try #require(await contactTask.value)
    #expect(contact.publicKey == requestedKey)
    #expect(contact.advertisedName == "Right")
    await session.stop()
  }

  @Test
  func `exportContact ignores contact URIs for other public keys`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let requestedKey = Data(repeating: 0x11, count: 32)
    let otherKey = Data(repeating: 0x22, count: 32)

    let exportTask = Task {
      try await session.exportContact(publicKey: requestedKey)
    }

    try await waitUntil("exportContact should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(makeContactURIPacket(publicKey: otherKey))
    await transport.simulateReceive(makeContactURIPacket(publicKey: requestedKey))

    let uri = try await exportTask.value
    #expect(uri.contains(requestedKey.hexString), "exportContact must return the card for the requested key")
    #expect(!uri.contains(otherKey.hexString), "exportContact must not return another contact's card")
    await session.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func `importPrivateKey ignores OK responses with payloads`() async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: commandTimeout, clientIdentifier: "MCTst"),
      clock: clock
    )

    try await startSession(session, transport: transport)
    try #require(clock.sleeperCount == 0)

    let importTask = Task {
      try await session.importPrivateKey(Data(repeating: 0x33, count: 64))
    }

    try await waitUntil("importPrivateKey should be sent") {
      await transport.sentData.count == 2
    }
    try await expireAfterIgnoredPayloadOK(session: session, transport: transport, clock: clock)

    let error = await #expect(throws: MeshCoreError.self) {
      try await importTask.value
    }
    guard case .timeout? = error else {
      Issue.record("Expected timeout after unrelated OK payload, got \(String(describing: error))")
      await session.stop()
      return
    }

    await session.stop()
  }

  @Test
  func `importPrivateKey refreshes cached self info after OK`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    let originalPublicKey = Data(repeating: 0x01, count: 32)
    let restoredPublicKey = Data(repeating: 0x44, count: 32)

    try await startSession(
      session,
      transport: transport,
      selfInfoPacket: makeSelfInfoPacket(publicKey: originalPublicKey, name: "Temp")
    )
    #expect(await session.currentSelfInfo?.publicKey == originalPublicKey)

    let importTask = Task {
      try await session.importPrivateKey(Data(repeating: 0x33, count: 64))
    }

    try await waitUntil("importPrivateKey should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateOK()

    try await waitUntil("appStart should be sent after importPrivateKey OK") {
      await transport.sentData.count == 3
    }

    await transport.simulateReceive(makeSelfInfoPacket(publicKey: restoredPublicKey, name: "Restored"))
    try await importTask.value

    let selfInfo = try #require(await session.currentSelfInfo)
    #expect(selfInfo.publicKey == restoredPublicKey)
    #expect(selfInfo.name == "Restored")
    await session.stop()
  }

  @Test
  func `importPrivateKey rejects a key that is not the expanded private-key length`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    let error = await #expect(throws: MeshCoreError.self) {
      try await session.importPrivateKey(Data(repeating: 0x33, count: PacketBuilder.publicKeySize))
    }
    guard case .invalidInput? = error else {
      Issue.record("Expected invalidInput for wrong-length private key, got \(String(describing: error))")
      return
    }
    let sentCount = await transport.sentData.count
    #expect(sentCount == 0, "Guard must fail before any frame is sent")
  }

  @Test
  func `exportPrivateKey throws featureDisabled on disabled response`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let exportTask = Task {
      try await session.exportPrivateKey()
    }

    try await waitUntil("exportPrivateKey should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(Data([ResponseCode.disabled.rawValue]))

    let error = await #expect(throws: MeshCoreError.self) {
      try await exportTask.value
    }
    guard case .featureDisabled? = error else {
      Issue.record("Expected featureDisabled, got \(String(describing: error))")
      await session.stop()
      return
    }

    await session.stop()
  }

  @Test
  func `disabled responses do not break unrelated requests`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let batteryTask = Task {
      try await session.getBattery()
    }

    try await waitUntil("getBattery should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateReceive(Data([ResponseCode.disabled.rawValue]))
    await transport.simulateReceive(makeBatteryPacket(level: 4018))

    let battery = try await batteryTask.value
    #expect(battery.level == 4018)
    await session.stop()
  }

  @Test
  func `requestStatus fails fast on device error before messageSent`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let target = Data(repeating: 0x31, count: 32)
    let statusTask = Task {
      try await session.requestStatus(from: target, priority: .interactive)
    }

    try await waitUntil("requestStatus should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 10)

    let error = await #expect(throws: MeshCoreError.self) {
      try await statusTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError for binary status request, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 10)
    await session.stop()
  }

  @Test
  func `requestStatus uses dedicated status command and room layout for typed room targets`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let target = Data(repeating: 0x31, count: 32)
    let expectedAck = Data([0xAA, 0xBB, 0xCC, 0xDD])

    let statusTask = Task {
      try await session.requestStatus(from: target, type: .room, priority: .interactive)
    }

    try await waitUntil("requestStatus should be sent") {
      await transport.sentData.count == 2
    }

    let sent = await transport.sentData[1]
    #expect(sent.first == CommandCode.sendStatusRequest.rawValue)

    await transport.simulateReceive(makeMessageSentPacket(expectedAck: expectedAck))
    // Dedicated STATUS_RESPONSE push; room counters packed where repeater rxAirtime sits.
    await transport.simulateReceive(
      makeStatusResponsePacket(
        publicKeyPrefix: Data(target.prefix(6)),
        battery: 1000,
        roomServerPostedCount: 17,
        roomServerPostPushCount: 9
      )
    )

    let status = try await statusTask.value
    #expect(status.battery == 1000)
    #expect(status.roomServerPostedCount == 17)
    #expect(status.roomServerPostPushCount == 9)
    #expect(status.rxAirtime == 0)
    await session.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func `requestStatus retransmits until a matching response arrives`() async throws {
    let overallTimeout: TimeInterval = 2
    let retransmitFloor: TimeInterval = 0.05
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: commandTimeout,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: overallTimeout,
        binaryRequestRetransmitInterval: retransmitFloor
      ),
      clock: clock
    )

    try await startSession(session, transport: transport)
    try #require(clock.sleeperCount == 0)

    let target = Data(repeating: 0x31, count: 32)
    let firstTag = Data([0x11, 0x22, 0x33, 0x44])
    let secondTag = Data([0x55, 0x66, 0x77, 0x88])

    let statusTask = Task {
      try await session.requestStatus(from: target, priority: .interactive)
    }

    try await waitUntil("first status request should be sent") {
      await transport.sentData.count == 2
    }
    // suggested 500ms × headroom 2 = 1s, still inside the 2s overall budget.
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: firstTag, timeoutMs: 500))
    try await fireNextRetransmit(on: clock, transport: transport, minimumSentCount: 3)
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: secondTag, timeoutMs: 500))

    // Status is routed by public-key prefix, not tag.
    await transport.simulateReceive(
      makeStatusResponsePacket(publicKeyPrefix: Data(target.prefix(6)), battery: 2200)
    )

    let status = try await statusTask.value
    #expect(status.battery == 2200)
    #expect(await transport.sentData.filter { $0.first == CommandCode.sendStatusRequest.rawValue }.count >= 2)
    await session.stop()
  }

  @Test(arguments: [true, false])
  func `status settlement owns the last retry host reply before a channel scope write`(replyArrives: Bool) async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: CancellationSensitiveTransport(base: transport),
      configuration: SessionConfiguration(
        defaultTimeout: 5, binaryRequestOverallTimeout: 10, binaryRequestRetransmitInterval: 0.1
      ),
      clock: clock
    )
    try await startSession(session, transport: transport)
    defer {
      Task {
        await transport.releaseHeldSend()
        await session.stop()
      }
    }

    let target = Data(repeating: 0x31, count: 32)
    let requestFrame = PacketBuilder.sendStatusRequest(to: target)
    let status = Task { try await session.requestStatus(from: target, priority: .interactive) }
    try await waitUntil("initial status request") { await transport.sentData.count == 2 }
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: Data([1, 2, 3, 4]), timeoutMs: 50))
    try await waitUntil("retry timer starts") {
      clock.sleeperCount == 1 && clock.nextSleepDuration == .seconds(0.1)
    }
    await transport.holdNextSend()
    clock.advanceToNextSleep()
    try await waitUntil("status retry is submitted and its write is pending") { await transport.sendIsWaiting }

    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    let scope = FloodScope.region("Alpha")
    let channel = Task {
      try await session.sendChannelMessage(channel: 1, text: "hello", timestamp: timestamp, floodScope: .scope(scope))
    }
    try await waitUntil("channel waits for status slot") {
      await session.requestResponseSerializer.waiterCountForTest == 1
    }
    await transport.simulateReceive(makeStatusResponsePacket(publicKeyPrefix: Data(target.prefix(6)), battery: 2200))
    try await waitUntil("the RF deadline is cancelled while the retry write is pending") {
      clock.sleeperCount == 0
    }
    await transport.releaseHeldSend()
    try await waitUntil("only the local host-reply timer remains") {
      clock.sleeperCount == 1 && clock.nextSleepDuration == .seconds(5)
    }
    try #require(await Array(transport.sentData.dropFirst()) == [requestFrame, requestFrame])

    if replyArrives {
      await transport.simulateError(code: ErrorCode.tableFull.rawValue)
      try await acknowledgeChannelFrames(on: transport, after: 3, scope: scope, timestamp: timestamp)
      try await channel.value
    } else {
      clock.advanceToNextSleep()
      // The scope command waits on its own clock after status releases the slot.
      try await waitUntil("scope command is submitted after status settles") {
        await transport.sentData.count == 4 && clock.sleeperCount == 1
      }
      clock.advanceToNextSleep()
      await #expect {
        try await channel.value
      } throws: { error in
        if case MeshCoreError.timeout = error { return true }
        return false
      }
      #expect(await transport.sentData.count == 4)
    }
    #expect(try await status.value.battery == 2200)
  }

  @Test(arguments: [true, false])
  func `telemetry timeout leaves channel replies attributable only when the host replied`(hostReplied: Bool) async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(binaryRequestOverallTimeout: 1, binaryRequestRetransmitInterval: nil),
      clock: clock
    )
    try await startSession(session, transport: transport)
    defer { Task { await session.stop() } }

    let target = Data(repeating: 0x31, count: 32)
    let telemetry = Task { try await session.requestTelemetry(from: target, priority: .interactive) }
    try await waitUntil("telemetry is submitted and waiting for host reply") {
      await transport.sentData.count == 2 && clock.sleeperCount == 1
    }
    if hostReplied {
      await session.dispatchForTesting(.messageSent(MessageSentInfo(
        route: 1, expectedAck: Data([1, 2, 3, 4]), suggestedTimeoutMs: 500
      )))
      try await waitUntil("telemetry RF deadline parks on test clock") {
        clock.sleeperCount == 1 && clock.nextSleepDuration == .seconds(1)
      }
    }
    clock.advanceToNextSleep()
    await #expect {
      try await telemetry.value
    } throws: { error in
      if case MeshCoreError.timeout = error { return true }
      return false
    }

    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    let scope = FloodScope.region("Alpha")
    let channel = Task {
      try await session.sendChannelMessage(channel: 1, text: "hello", timestamp: timestamp, floodScope: .scope(scope))
    }
    if hostReplied {
      try await acknowledgeChannelFrames(on: transport, after: 2, scope: scope, timestamp: timestamp)
      try await channel.value
    } else {
      // The scope command waits on its own clock after telemetry releases the slot.
      try await waitUntil("scope command is submitted after telemetry times out") {
        await transport.sentData.count == 3 && clock.sleeperCount == 1
      }
      clock.advanceToNextSleep()
      await #expect {
        try await channel.value
      } throws: { error in
        if case MeshCoreError.timeout = error { return true }
        return false
      }
      #expect(await transport.sentData.count == 3)
    }
  }

  @Test
  func `requestTelemetry reports timeout budget via onTimeoutKnown`() async throws {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(binaryRequestOverallTimeout: 17, binaryRequestRetransmitInterval: nil),
      clock: clock
    )
    try await startSession(session, transport: transport)
    defer { Task { await session.stop() } }

    let target = Data(repeating: 0x32, count: 32)
    let recordedBudgets = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])
    let telemetry = Task {
      try await session.requestTelemetry(from: target, priority: .background) { budget in
        recordedBudgets.withLock { $0.append(budget) }
      }
    }
    try await waitUntil("telemetry is submitted") {
      await transport.sentData.count == 2 && clock.sleeperCount == 1
    }
    let tag = Data([0x11, 0x22, 0x33, 0x44])
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: tag, timeoutMs: 500))
    try await waitUntil("onTimeoutKnown called") {
      recordedBudgets.withLock { $0 } == [17]
    }
    var response = Data([ResponseCode.binaryResponse.rawValue, 0x00])
    response.append(tag)
    await transport.simulateReceive(response)
    _ = try await telemetry.value
  }

  private struct CancellationSensitiveTransport: MeshTransport {
    let base: MockTransport

    var receivedData: AsyncStream<Data> {
      get async { await base.receivedData }
    }

    var isConnected: Bool {
      get async { await base.isConnected }
    }

    func connect() async throws {
      try await base.connect()
    }

    func disconnect() async {
      await base.disconnect()
    }

    func send(_ data: Data) async throws {
      try await base.send(data)
      if Task.isCancelled { throw MeshTransportError.sendFailed("cancelled after submission") }
    }
  }

  @Test(arguments: ["", "  KD7ABC\nch 31\n"], [Data(), Data(repeating: 0, count: 8)])
  func `owner info stops at the null terminator and preserves text`(ownerInfo: String, padding: Data) async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )
    try await startSession(session, transport: transport)

    let tag = Data([0x11, 0x22, 0x33, 0x44])
    let request = Task {
      try await session.requestOwnerInfo(from: Data(repeating: 0x31, count: 32), priority: .interactive)
    }
    try await waitUntil("owner info request should be sent") {
      await transport.sentData.count == 2
    }
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: tag))

    var response = Data([ResponseCode.binaryResponse.rawValue, 0x00])
    response.append(tag)
    response.append(contentsOf: "v1.18.0\nRepeater AB\n\(ownerInfo)".utf8)
    response.append(padding)
    await transport.simulateReceive(response)

    let info = try await request.value
    #expect(info.firmwareVersion == "v1.18.0")
    #expect(info.nodeName == "Repeater AB")
    #expect(info.ownerInfo == ownerInfo)
    await session.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func `binary response matches any retransmit tag from the same exchange`() async throws {
    let overallTimeout: TimeInterval = 2
    let retransmitFloor: TimeInterval = 0.05
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: commandTimeout,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: overallTimeout,
        binaryRequestRetransmitInterval: retransmitFloor
      ),
      clock: clock
    )

    try await startSession(session, transport: transport)
    try #require(clock.sleeperCount == 0)

    let target = Data(repeating: 0x31, count: 32)
    let firstTag = Data([0x11, 0x22, 0x33, 0x44])
    let secondTag = Data([0x55, 0x66, 0x77, 0x88])
    let firstPayload = Data([0xA1])

    let telemetryTask = Task {
      try await session.requestTelemetry(from: target, priority: .interactive)
    }

    try await waitUntil("first telemetry request should be sent") {
      await transport.sentData.count == 2
    }
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: firstTag, timeoutMs: 500))
    try await fireNextRetransmit(on: clock, transport: transport, minimumSentCount: 3)
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: secondTag, timeoutMs: 500))

    await transport.simulateReceive(makeBinaryTelemetryResponsePacket(tag: firstTag, lppPayload: firstPayload))

    let telemetry = try await telemetryTask.value
    #expect(telemetry.rawData == firstPayload)
    await session.stop()
  }

  @Test
  func `binary response with a tag this exchange never sent is ignored`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: 2.0,
        binaryRequestRetransmitInterval: nil
      )
    )

    try await startSession(session, transport: transport)

    let target = Data(repeating: 0x31, count: 32)
    let sentTag = Data([0x11, 0x22, 0x33, 0x44])
    let foreignTag = Data([0x99, 0x88, 0x77, 0x66])
    let acceptedPayload = Data([0xA1])

    let telemetryTask = Task {
      try await session.requestTelemetry(from: target, priority: .interactive)
    }

    try await waitUntil("telemetry request should be sent") {
      await transport.sentData.count == 2
    }
    await transport.simulateReceive(makeMessageSentPacket(expectedAck: sentTag, timeoutMs: 500))
    await transport.simulateReceive(makeBinaryTelemetryResponsePacket(tag: foreignTag, lppPayload: Data([0xBB])))

    await transport.simulateReceive(makeBinaryTelemetryResponsePacket(tag: sentTag, lppPayload: acceptedPayload))

    let telemetry = try await telemetryTask.value
    #expect(telemetry.rawData == acceptedPayload)
    await session.stop()
  }

  @Test
  func `binary response before any messageSent is ignored`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: 2.0,
        binaryRequestRetransmitInterval: nil
      )
    )

    try await startSession(session, transport: transport)

    let target = Data(repeating: 0x31, count: 32)
    let tag = Data([0x11, 0x22, 0x33, 0x44])
    let acceptedPayload = Data([0xA1])

    let telemetryTask = Task {
      try await session.requestTelemetry(from: target, priority: .interactive)
    }

    try await waitUntil("telemetry request should be sent") {
      await transport.sentData.count == 2
    }
    await transport.simulateReceive(makeBinaryTelemetryResponsePacket(tag: tag, lppPayload: Data([0xBB])))

    await transport.simulateReceive(makeMessageSentPacket(expectedAck: tag, timeoutMs: 500))
    await transport.simulateReceive(makeBinaryTelemetryResponsePacket(tag: tag, lppPayload: acceptedPayload))

    let telemetry = try await telemetryTask.value
    #expect(telemetry.rawData == acceptedPayload)
    await session.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func `requestStatus times out after the overall budget without a reply`() async throws {
    // Overall stays longer than suggested 50ms × headroom 2 (100ms) so one resend lands first.
    let overallTimeout: TimeInterval = 0.5
    let retransmitFloor: TimeInterval = 0.05
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: commandTimeout,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: overallTimeout,
        binaryRequestRetransmitInterval: retransmitFloor
      ),
      clock: clock
    )

    try await startSession(session, transport: transport)
    try #require(clock.sleeperCount == 0)

    let target = Data(repeating: 0x31, count: 32)
    let statusTask = Task {
      try await session.requestStatus(from: target, priority: .interactive)
    }

    try await waitUntil("requestStatus should be sent") {
      await transport.sentData.count == 2 && clock.sleeperCount == 1
    }
    await transport.simulateReceive(
      makeMessageSentPacket(expectedAck: Data([0x01, 0x02, 0x03, 0x04]), timeoutMs: 50)
    )
    try await fireNextRetransmit(on: clock, transport: transport, minimumSentCount: 3)
    await transport.simulateReceive(
      makeMessageSentPacket(expectedAck: Data([0x05, 0x06, 0x07, 0x08]), timeoutMs: 50)
    )
    try await waitUntil("final budget timer should park on test clock") {
      clock.sleeperCount == 1 && (clock.nextSleepDuration ?? .seconds(commandTimeout)) < .seconds(commandTimeout)
    }
    clock.advance(by: .seconds(overallTimeout))

    let error = await #expect(throws: MeshCoreError.self) {
      try await statusTask.value
    }
    guard case .timeout? = error else {
      Issue.record("Expected timeout after overall budget, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(await transport.sentData.filter { $0.first == CommandCode.sendStatusRequest.rawValue }.count >= 2)
    await session.stop()
  }

  @Test
  func `requestTelemetry fails fast on device error before messageSent`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let target = Data(repeating: 0x31, count: 32)
    let telemetryTask = Task {
      try await session.requestTelemetry(from: target, priority: .interactive)
    }

    try await waitUntil("requestTelemetry should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 11)

    let error = await #expect(throws: MeshCoreError.self) {
      try await telemetryTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError for binary telemetry request, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 11)
    await session.stop()
  }

  @Test
  func `sendMessage fails fast on device error`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let messageTask = Task {
      try await session.sendMessage(
        to: Data(repeating: 0x11, count: 32),
        text: "hello"
      )
    }

    try await waitUntil("sendMessage should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 5)

    let error = await #expect(throws: MeshCoreError.self) {
      try await messageTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 5)
    await session.stop()
  }

  @Test
  func `sendKeepAlive fails fast on device error`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let keepAliveTask = Task {
      try await session.sendKeepAlive(
        to: Data(repeating: 0x22, count: 32),
        syncSince: 0
      )
    }

    try await waitUntil("sendKeepAlive should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 3)

    let error = await #expect(throws: MeshCoreError.self) {
      try await keepAliveTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 3)
    await session.stop()
  }

  @Test
  func `exportPrivateKey fails fast on device error`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let exportTask = Task {
      try await session.exportPrivateKey()
    }

    try await waitUntil("exportPrivateKey should be sent") {
      await transport.sentData.count == 2
    }

    await transport.simulateError(code: 8)

    let error = await #expect(throws: MeshCoreError.self) {
      try await exportTask.value
    }
    guard case let .deviceError(code)? = error else {
      Issue.record("Expected deviceError, got \(String(describing: error))")
      await session.stop()
      return
    }
    #expect(code == 8)
    await session.stop()
  }

  @Test
  func `binary request serializes behind a concurrent text command`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    // Text command acquires the unified serializer first.
    let keepAliveTask = Task {
      try await session.sendKeepAlive(
        to: Data(repeating: 0x22, count: 32),
        syncSince: 0
      )
    }

    try await waitUntil("sendKeepAlive should be sent") {
      await transport.sentData.count == 2
    }

    let target = Data(repeating: 0x31, count: 32)
    let statusTask = Task {
      try await session.requestStatus(from: target, priority: .interactive)
    }

    try await waitUntil("the next command should wait on the gate") {
      await session.meshRequestGate.queuedWaiterCount == 1
    }
    #expect(await transport.sentData.count == 2, "binary request must not send while a text command is in flight")

    // The error belongs to the in-flight text command only.
    await transport.simulateError(code: 42)

    let keepAliveError = await #expect(throws: MeshCoreError.self) {
      try await keepAliveTask.value
    }
    guard case let .deviceError(keepAliveCode)? = keepAliveError else {
      Issue.record("Expected keepAlive deviceError, got \(String(describing: keepAliveError))")
      await session.stop()
      return
    }
    #expect(keepAliveCode == 42)

    // Only after the text command releases the serializer does the binary request send.
    try await waitUntil("requestStatus should send after the text command completes") {
      await transport.sentData.count == 3
    }

    await transport.simulateError(code: 43)

    let statusError = await #expect(throws: MeshCoreError.self) {
      try await statusTask.value
    }
    guard case let .deviceError(statusCode)? = statusError else {
      Issue.record("Expected status deviceError, got \(String(describing: statusError))")
      await session.stop()
      return
    }
    #expect(statusCode == 43, "binary request runs as its own exchange after the text command")

    await session.stop()
  }

  @Test
  func `binary request errors release the serializer for following requests`() async throws {
    let transport = MockTransport()
    // Disable in-exchange retransmit so this serialization test is not
    // sensitive to parallel-suite scheduling of retransmit sleeps.
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(
        defaultTimeout: 10,
        clientIdentifier: "MCTst",
        binaryRequestOverallTimeout: 2.0,
        binaryRequestRetransmitInterval: nil
      )
    )

    try await startSession(session, transport: transport)

    let firstTarget = Data(repeating: 0x31, count: 32)
    let secondTarget = Data(repeating: 0x42, count: 32)

    let statusTask = Task {
      try await session.requestStatus(from: firstTarget, priority: .interactive)
    }
    try await waitUntil("first binary request should be sent") {
      await transport.sentData.count == 2
    }
    #expect(await transport.sentData.last == PacketBuilder.sendStatusRequest(to: firstTarget))

    let telemetryTask = Task {
      try await session.requestTelemetry(from: secondTarget, priority: .interactive)
    }

    try await waitUntil("the next command should wait on the gate") {
      await session.meshRequestGate.queuedWaiterCount == 1
    }
    #expect(await transport.sentData.count == 2)

    await transport.simulateError(code: 12)

    let statusError = await #expect(throws: MeshCoreError.self) {
      try await statusTask.value
    }
    guard case let .deviceError(firstCode)? = statusError else {
      Issue.record("Expected first binary request to fail with deviceError, got \(String(describing: statusError))")
      await session.stop()
      return
    }
    #expect(firstCode == 12)

    try await waitUntil("second binary request should send after the first one fails") {
      await transport.sentData.count == 3
    }
    #expect(await transport.sentData.last == PacketBuilder.getSelfTelemetry(destination: secondTarget))

    await transport.simulateError(code: 13)

    let telemetryError = await #expect(throws: MeshCoreError.self) {
      try await telemetryTask.value
    }
    guard case let .deviceError(secondCode)? = telemetryError else {
      Issue.record("Expected second binary request to fail with deviceError, got \(String(describing: telemetryError))")
      await session.stop()
      return
    }
    #expect(secondCode == 13)
    await session.stop()
  }

  @Test
  func `a response orphaned by a cancelled command is not delivered to the next command`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    // Command #1 is sent, then cancelled after its write has gone out — the radio
    // still owes a response. getBattery is a singleton matcher whose value we control,
    // so a stolen response surfaces as the wrong battery level on command #2.
    let orphanedLevel: UInt16 = 1111
    let correctLevel: UInt16 = 2222

    let firstBattery = Task { try await session.getBattery() }
    try await waitUntil("first getBattery should be sent") {
      await transport.sentData.count == 2
    }

    firstBattery.cancel()
    _ = try? await firstBattery.value

    // Command #2 issued after the cancellation.
    let secondBattery = Task { try await session.getBattery() }

    // Confirm the next command is queued before the orphan lands.
    try await waitUntil("the next command should wait on the serializer") {
      await session.requestResponseSerializer.waiterCountForTest == 1
    }

    // The radio's late response to the cancelled command #1.
    await transport.simulateReceive(makeBatteryPacket(level: orphanedLevel))

    try await waitUntil("second getBattery should be sent") {
      await transport.sentData.count == 3
    }

    // Command #2's own response.
    await transport.simulateReceive(makeBatteryPacket(level: correctLevel))

    let battery = try await secondBattery.value
    #expect(battery.level == correctLevel, "command #2 must not receive command #1's orphaned response")
    await session.stop()
  }

  @Test
  func `concurrent unicast send and binary request do not share one messageSent`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    let statusTarget = Data(repeating: 0x31, count: 32)
    let messageTarget = Data(repeating: 0x11, count: 32)
    let statusAck = Data([0xAA, 0xBB, 0xCC, 0xDD])
    let messageAck = Data([0x11, 0x22, 0x33, 0x44])

    let statusTask = Task { try await session.requestStatus(from: statusTarget, type: .room, priority: .interactive) }
    try await waitUntil("requestStatus should be sent") {
      await transport.sentData.count == 2
    }

    let messageTask = Task { try await session.sendMessage(to: messageTarget, text: "hi") }

    try await waitUntil("the next command should wait on the serializer") {
      await session.requestResponseSerializer.waiterCountForTest == 1
    }

    await transport.simulateReceive(makeMessageSentPacket(expectedAck: statusAck))

    try await waitUntil("sendMessage should send while status waits on RF") {
      await transport.sentData.count == 3
    }

    await transport.simulateReceive(makeMessageSentPacket(expectedAck: messageAck))

    let info = try await messageTask.value
    #expect(info.expectedAck == messageAck, "sendMessage must not consume the binary request's messageSent")

    await transport.simulateReceive(
      makeStatusResponsePacket(
        publicKeyPrefix: Data(statusTarget.prefix(6)),
        battery: 1234,
        roomServerPostedCount: 5,
        roomServerPostPushCount: 2
      )
    )

    let status = try await statusTask.value
    #expect(status.battery == 1234)
    await session.stop()
  }

  @Test
  func `a command cancelled while waiting on the serializer never writes`() async throws {
    let transport = MockTransport()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: 10, clientIdentifier: "MCTst")
    )

    try await startSession(session, transport: transport)

    // Command #1 holds the serializer.
    let first = Task { try await session.factoryReset() }
    try await waitUntil("first command should be sent") {
      await transport.sentData.count == 2
    }

    // Command #2 parks in acquire() behind command #1.
    let second = Task { try await session.sendAdvertisement(flood: true) }
    try await waitUntil("the next command should wait on the serializer") {
      await session.requestResponseSerializer.waiterCountForTest == 1
    }
    #expect(await transport.sentData.count == 2, "second command must wait behind the first")

    // Cancel #2 while it is still parked, then let #1 finish so #2 acquires.
    second.cancel()
    await transport.simulateOK()
    try await first.value

    let error = await #expect(throws: CancellationError.self) {
      try await second.value
    }
    #expect(error != nil)
    #expect(
      await transport.sentData.count == 2,
      "a command cancelled before acquiring the serializer must not commit a write"
    )
    await session.stop()
  }
}

private let commandTimeout: TimeInterval = 10

/// Delivers an OK that carries a payload, proves the waiter ignored it, then fires the command timeout.
private func expireAfterIgnoredPayloadOK(
  session: MeshCoreSession,
  transport: MockTransport,
  clock: TestClock
) async throws {
  try await waitUntil("command timeout should park on the test clock") {
    clock.sleeperCount == 1
  }
  let delivered = OSAllocatedUnfairLock(initialState: false)
  let events = await session.events()
  let watcher = Task {
    for await event in events {
      if case let .ok(value) = event, value == 7 {
        delivered.withLock { $0 = true }
        return
      }
    }
  }
  await transport.simulateOK(value: 7)
  try await waitUntil("payload OK should be dispatched") {
    delivered.withLock { $0 }
  }
  watcher.cancel()
  // The matcher shares that dispatch. Let it ignore the payload before the timeout sleeper resumes.
  for _ in 0..<8 {
    await Task.yield()
  }
  try #require(clock.sleeperCount == 1, "payload OK must not complete the command")
  clock.advance(by: .seconds(commandTimeout))
}

/// Wakes the earliest parked sleeper, which is the retransmit spacing while the overall budget is longer.
private func fireNextRetransmit(
  on clock: TestClock,
  transport: MockTransport,
  minimumSentCount: Int
) async throws {
  try await waitUntil("retransmit timer should park on the test clock") {
    clock.sleeperCount == 1 && (clock.nextSleepDuration ?? .seconds(commandTimeout)) < .seconds(commandTimeout)
  }
  clock.advanceToNextSleep()
  try await waitUntil("request should retransmit") {
    await transport.sentData.count >= minimumSentCount
  }
  try #require(clock.sleeperCount >= 1, "overall budget should stay parked after one retransmit")
}

private func acknowledgeChannelFrames(
  on transport: MockTransport,
  after priorFrameCount: Int,
  scope: FloodScope,
  timestamp: Date
) async throws {
  let frames = [
    PacketBuilder.setFloodScope(scope.scopeKey()),
    PacketBuilder.sendChannelMessage(channel: 1, text: "hello", timestamp: timestamp),
    PacketBuilder.setFloodScope(FloodScope.disabled.scopeKey())
  ]
  for (offset, frame) in frames.enumerated() {
    let index = priorFrameCount + offset
    try await waitUntil("channel scope, message and reset must be sent in order") {
      await transport.sentData.count > index
    }
    try #require(await transport.sentData[index] == frame)
    await transport.simulateOK()
  }
}

private func startSession(
  _ session: MeshCoreSession,
  transport: MockTransport,
  selfInfoPacket: Data = makeSelfInfoPacket()
) async throws {
  let startTask = Task {
    try await session.start()
  }

  try await waitUntil("transport should send appStart before session starts") {
    await transport.sentData.count == 1
  }

  await transport.simulateReceive(selfInfoPacket)
  try await startTask.value
}

private func makeSelfInfoPacket(
  publicKey: Data = Data(repeating: 0x01, count: 32),
  name: String = "Test"
) -> Data {
  var payload = Data()
  payload.append(1)
  payload.append(UInt8(bitPattern: 22))
  payload.append(UInt8(bitPattern: 22))
  payload.append(publicKey)
  payload.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })
  payload.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })
  payload.append(0)
  payload.append(0)
  payload.append(0)
  payload.append(0)
  payload.append(contentsOf: withUnsafeBytes(of: UInt32(915_000).littleEndian) { Array($0) })
  payload.append(contentsOf: withUnsafeBytes(of: UInt32(125_000).littleEndian) { Array($0) })
  payload.append(7)
  payload.append(5)
  payload.append(contentsOf: name.utf8)

  var packet = Data([ResponseCode.selfInfo.rawValue])
  packet.append(payload)
  return packet
}

private func makeBatteryPacket(level: UInt16) -> Data {
  var packet = Data([ResponseCode.battery.rawValue])
  packet.append(contentsOf: withUnsafeBytes(of: level.littleEndian) { Array($0) })
  return packet
}

private func makeMessageSentPacket(
  type: UInt8 = 0,
  expectedAck: Data,
  timeoutMs: UInt32 = 5000
) -> Data {
  var packet = Data([ResponseCode.messageSent.rawValue])
  packet.append(type)
  packet.append(expectedAck)
  packet.append(contentsOf: withUnsafeBytes(of: timeoutMs.littleEndian) { Array($0) })
  return packet
}

private func makeContactURIPacket(publicKey: Data) -> Data {
  var packet = Data([ResponseCode.contactURI.rawValue])
  packet.append(publicKey)
  // Trailing card bytes (timestamp/signature/app data) follow the public key; their
  // contents are irrelevant to the requested-key echo guard.
  packet.append(Data(repeating: 0xCD, count: 8))
  return packet
}

private func makeTelemetryPacket(publicKeyPrefix: Data, lppPayload: Data) -> Data {
  var packet = Data([ResponseCode.telemetryResponse.rawValue])
  packet.append(0x00)
  packet.append(publicKeyPrefix)
  packet.append(lppPayload)
  return packet
}

private func makeStatusResponsePacket(
  publicKeyPrefix: Data,
  battery: UInt16,
  roomServerPostedCount: UInt16 = 0,
  roomServerPostPushCount: UInt16 = 0
) -> Data {
  var packet = Data([ResponseCode.statusResponse.rawValue, 0x00])
  packet.append(publicKeyPrefix)
  packet.append(contentsOf: withUnsafeBytes(of: battery.littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt16(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: Int16(-110).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: Int16(-85).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(100).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(50).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(25).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(3600).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(5).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(10).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(15).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(20).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt16(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: Int16(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt16(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt16(0).littleEndian) { Array($0) })
  // Trailing 4 bytes: repeater rxAirtime, or packed room posted/postPush when requested.
  var trailing = UInt32(roomServerPostedCount)
  trailing |= UInt32(roomServerPostPushCount) << 16
  packet.append(contentsOf: withUnsafeBytes(of: trailing.littleEndian) { Array($0) })
  return packet
}

private func makeBinaryStatusResponsePacket(
  tag: Data,
  battery: UInt16,
  roomServerPostedCount: UInt16,
  roomServerPostPushCount: UInt16
) -> Data {
  var packet = Data([ResponseCode.binaryResponse.rawValue])
  packet.append(0x00)
  packet.append(tag)

  var payload = Data(repeating: 0, count: 52)
  payload.replaceSubrange(0..<2, with: withUnsafeBytes(of: battery.littleEndian) { Array($0) })
  payload.replaceSubrange(48..<50, with: withUnsafeBytes(of: roomServerPostedCount.littleEndian) { Array($0) })
  payload.replaceSubrange(50..<52, with: withUnsafeBytes(of: roomServerPostPushCount.littleEndian) { Array($0) })

  packet.append(payload)
  return packet
}

/// Wire: [0x8C][requestType:1][tag:4][LPP payload...]
private func makeBinaryTelemetryResponsePacket(tag: Data, lppPayload: Data = Data()) -> Data {
  var packet = Data([ResponseCode.binaryResponse.rawValue])
  packet.append(0x00)
  packet.append(tag)
  packet.append(lppPayload)
  return packet
}

private func makeChannelInfoPacket(index: UInt8, name: String, secret: Data) -> Data {
  var packet = Data([ResponseCode.channelInfo.rawValue, index])
  let nameBytes = Array(name.utf8.prefix(31))
  packet.append(contentsOf: nameBytes)
  packet.append(0)
  if nameBytes.count < 31 {
    packet.append(Data(repeating: 0, count: 31 - nameBytes.count))
  }
  packet.append(secret)
  return packet
}

private func makeContactsStartPacket(count: UInt32) -> Data {
  var packet = Data([ResponseCode.contactStart.rawValue])
  packet.append(contentsOf: withUnsafeBytes(of: count.littleEndian) { Array($0) })
  return packet
}

private func makeContactsEndPacket(lastModified: UInt32) -> Data {
  var packet = Data([ResponseCode.contactEnd.rawValue])
  packet.append(contentsOf: withUnsafeBytes(of: lastModified.littleEndian) { Array($0) })
  return packet
}

private func makeContactPacket(publicKey: Data, name: String) -> Data {
  var packet = Data([ResponseCode.contact.rawValue])
  packet.append(publicKey)
  packet.append(ContactType.chat.rawValue)
  packet.append(ContactFlags().rawValue)
  packet.append(0xFF)
  packet.append(Data(repeating: 0, count: 64))

  let nameBytes = Array(name.utf8.prefix(31))
  packet.append(contentsOf: nameBytes)
  packet.append(0)
  if nameBytes.count < 31 {
    packet.append(Data(repeating: 0, count: 31 - nameBytes.count))
  }

  packet.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })
  packet.append(contentsOf: withUnsafeBytes(of: UInt32(0).littleEndian) { Array($0) })
  return packet
}
