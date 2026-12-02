import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("CLI session selection", .timeLimit(.minutes(1)))
@MainActor
struct CLISessionSelectionTests {
  @Test
  func `minimum integer session number reports an error without changing the active session`() async throws {
    let viewModel = CLIToolViewModel()
    let activeSession = CLISession.local(deviceName: "Test radio")
    viewModel.activeSession = activeSession

    viewModel.executeCommand("session \(Int.min)")
    try await waitUntil("Session command should finish") { !viewModel.isWaitingForResponse }

    #expect(viewModel.activeSession == activeSession)
    let output = try #require(viewModel.outputLines.last)
    #expect(output.type == .error)
    #expect(output.text == "\(L10n.Tools.Tools.Cli.sessionNotFound) \(Int.min)")
  }

  @Test(arguments: [Int.min, Int.min + 1, -1, 0, 4, Int.max], ["session ", "s"])
  func `invalid numeric sessions preserve the active remote session`(number: Int, commandPrefix: String) async throws {
    let viewModel = makeViewModel()
    let activeSession = try #require(viewModel.remoteSessions.last)
    viewModel.activeSession = activeSession

    viewModel.executeCommand("\(commandPrefix)\(number)")
    try await waitUntil("Session command should finish") { !viewModel.isWaitingForResponse }

    #expect(viewModel.activeSession == activeSession)
    let output = try #require(viewModel.outputLines.last)
    #expect(output.type == .error)
    #expect(output.text == "\(L10n.Tools.Tools.Cli.sessionNotFound) \(number)")
  }

  @Test(arguments: [
    ("session 1", "Test radio"), ("s1", "Test radio"),
    ("session 2", "Alpha"), ("s2", "Alpha"),
    ("session 3", "Bravo"), ("s3", "Bravo"),
    ("session local", "Test radio"),
    ("session bravo", "Bravo"), ("session ALPHA", "Alpha")
  ])
  func `valid session selectors keep their existing mapping`(command: String, expectedName: String) async throws {
    let viewModel = makeViewModel()
    viewModel.activeSession = viewModel.remoteSessions.last

    viewModel.executeCommand(command)
    try await waitUntil("Session command should finish") { !viewModel.isWaitingForResponse }

    let activeSession = try #require(viewModel.activeSession)
    #expect(activeSession.name == expectedName)
    if expectedName == viewModel.localDeviceName {
      #expect(activeSession.isLocal)
    } else {
      #expect(activeSession == viewModel.remoteSessions.first { $0.name == expectedName })
    }
    #expect(viewModel.outputLines.last?.type == .success)
  }

  private func makeViewModel() -> CLIToolViewModel {
    let viewModel = CLIToolViewModel()
    viewModel.localDeviceName = "Test radio"
    viewModel.remoteSessions = [
      .remote(id: UUID(), name: "Alpha", pathLength: 1, remoteTarget: .repeater),
      .remote(id: UUID(), name: "Bravo", pathLength: 2, remoteTarget: .room)
    ]
    return viewModel
  }

  @Test
  func `re-logging in updates the existing session slot without duplicating it`() async throws {
    let radioID = UUID()
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(transport: transport, clock: clock)
    let store = try PersistenceStore(modelContainer: PersistenceStore.createContainer(inMemory: true))
    let services = ServiceContainer(session: session, dataStore: store, radioID: radioID)

    let startTask = Task { try await session.start() }
    try await waitUntil("appStart sent") { await transport.sentData.contains { $0.first == CommandCode.appStart.rawValue } }
    await transport.simulateReceive(makeSelfInfoPacket())
    try await startTask.value

    await services.startEventMonitoring(radioID: radioID, enableAutoFetch: false)
    defer { Task { await session.stop() } }

    let alphaKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    var bravoKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    if bravoKey == alphaKey {
      bravoKey[0] &+= 1
    }

    let alpha = makeRepeaterContact(radioID: radioID, publicKey: alphaKey, name: "Alpha", outPathLength: 1)
    let bravo = makeRepeaterContact(radioID: radioID, publicKey: bravoKey, name: "Bravo", outPathLength: 2)
    let alphaRenamed = makeRepeaterContact(radioID: radioID, publicKey: alphaKey, name: "Alpha Renamed", outPathLength: 3)
    try await store.saveContact(alpha)
    try await store.saveContact(bravo)
    defer {
      Task {
        try? await services.remoteNodeService.deletePassword(forContact: alpha)
        try? await services.remoteNodeService.deletePassword(forContact: bravo)
      }
    }

    let viewModel = CLIToolViewModel()
    viewModel.configure(
      dependencies: CLIToolViewModel.Dependencies(
        repeaterAdminService: { services.repeaterAdminService },
        remoteNodeService: { services.remoteNodeService },
        settingsService: { nil },
        dataStore: { store },
        radioID: { radioID },
        connectedDevice: { nil },
        powerOffRadio: {},
        powerOffCancelAvailable: { false }
      ),
      localDeviceName: "Test radio",
      sendSelfAdvert: { _ in }
    )
    defer { viewModel.cleanup() }

    try await logIn(viewModel: viewModel, contact: alpha, expectedSendCount: 1, transport: transport)
    let originalAlphaID = try #require(viewModel.remoteSessions.first?.id)
    viewModel.switchToLocal()

    try await logIn(viewModel: viewModel, contact: bravo, expectedSendCount: 2, transport: transport)
    viewModel.switchToLocal()

    try await logIn(viewModel: viewModel, contact: alphaRenamed, expectedSendCount: 3, transport: transport)

    #expect(viewModel.remoteSessions.count == 2)
    #expect(viewModel.remoteSessions[0].id == originalAlphaID)
    #expect(viewModel.remoteSessions[0].name == "Alpha Renamed")
    #expect(viewModel.remoteSessions[0].pathLength == 3)
    #expect(viewModel.remoteSessions[1].name == "Bravo")
    #expect(viewModel.activeSession == viewModel.remoteSessions[0])

    let outputStart = viewModel.outputLines.count
    viewModel.showSessionList()
    let listLines = viewModel.outputLines.dropFirst(outputStart).map(\.text)
    #expect(listLines.filter { $0.contains("@Alpha Renamed") }.count == 1)
    #expect(listLines.contains { $0.contains("* 2. @Alpha Renamed") })
    #expect(listLines.contains { $0.contains("  3. @Bravo") })
  }

  private func logIn(
    viewModel: CLIToolViewModel,
    contact: ContactDTO,
    expectedSendCount: Int,
    transport: MockTransport
  ) async throws {
    let responder = Task {
      try await waitUntil("sendLogin \(expectedSendCount) sent") {
        await transport.sentData.filter { $0.first == CommandCode.sendLogin.rawValue }.count == expectedSendCount
      }
      await transport.simulateReceive(makeMessageSentPacket(
        expectedAck: Data([0x01, 0x02, 0x03, UInt8(expectedSendCount)]),
        suggestedTimeoutMs: 1000
      ))
      await transport.simulateReceive(makeLoginSuccessPacket(
        publicKeyPrefix: Data(contact.publicKey.prefix(6)),
        isAdmin: true
      ))
    }
    await viewModel.completeLogin(contact: contact, password: "secret")
    try await responder.value
  }

  private func makeRepeaterContact(
    radioID: UUID,
    publicKey: Data,
    name: String,
    outPathLength: UInt8
  ) -> ContactDTO {
    ContactDTO(from: Contact(
      radioID: radioID,
      publicKey: publicKey,
      name: name,
      typeRawValue: ContactType.repeater.rawValue,
      outPathLength: outPathLength,
      outPath: Data(repeating: 0x10, count: Int(outPathLength)),
      lastHeardTimestamp: 0
    ))
  }

  private func makeSelfInfoPacket() -> Data {
    var payload = Data([1, UInt8(bitPattern: 22), UInt8(bitPattern: 22)])
    payload.append(Data(repeating: 0x01, count: 32))
    payload.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
    payload.append(contentsOf: [0, 0, 0, 0])
    payload.append(contentsOf: withUnsafeBytes(of: UInt32(915_000).littleEndian) { Array($0) })
    payload.append(contentsOf: withUnsafeBytes(of: UInt32(125_000).littleEndian) { Array($0) })
    payload.append(contentsOf: [7, 5])
    payload.append(contentsOf: "Test".utf8)
    return Data([ResponseCode.selfInfo.rawValue]) + payload
  }

  private func makeMessageSentPacket(expectedAck: Data, suggestedTimeoutMs: UInt32) -> Data {
    var packet = Data([ResponseCode.messageSent.rawValue, 0])
    packet.append(expectedAck)
    packet.append(contentsOf: withUnsafeBytes(of: suggestedTimeoutMs.littleEndian) { Array($0) })
    return packet
  }

  private func makeLoginSuccessPacket(publicKeyPrefix: Data, isAdmin: Bool) -> Data {
    var packet = Data([ResponseCode.loginSuccess.rawValue, isAdmin ? 0x01 : 0x00])
    packet.append(publicKeyPrefix)
    packet.append(contentsOf: [0, 0, 0, 0])
    packet.append(0x00)
    packet.append(0x02)
    return packet
  }
}
