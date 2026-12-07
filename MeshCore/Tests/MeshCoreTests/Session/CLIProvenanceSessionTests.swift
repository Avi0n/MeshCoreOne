// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
@testable import MeshCore
import MeshCoreTestSupport
import Testing

@Suite("CLI request provenance", .timeLimit(.minutes(1)))
struct CLIProvenanceSessionTests {
  private static let commandTimeout: TimeInterval = 10

  @Test
  func `bare error cannot reject tagged command`() async throws {
    let (transport, session, _) = try await Self.startedSession()
    do {
      let command = Task { try await session.runCliCommand("AD|set wifi.enabled 0") }
      do {
        try await waitUntil("tagged setter is physically submitted") { await transport.sentData.count == 2 }
        await transport.simulateReceive(Data([ResponseCode.error.rawValue, 1]))
        await transport.simulateReceive(Self.reply("AD|> wifi.enabled updated (reboot to apply)"))
        let result = await command.result
        switch result {
        case let .success(reply):
          #expect(reply == "AD|> wifi.enabled updated (reboot to apply)")
        case .failure:
          Issue.record("A bare device error cannot identify a tagged command as rejected")
        }
        let later = Task { try await session.runCliCommand("AE|get wifi.enabled") }
        do {
          try await waitUntil("later command physically submits") { await transport.sentData.count == 3 }
          await transport.simulateReceive(Self.reply("AE|> 0"))
          #expect(try await later.value == "AE|> 0")
        } catch {
          await session.stop()
          _ = await later.result
          throw error
        }
      } catch {
        await session.stop()
        _ = await command.result
        throw error
      }
      await session.stop()
      await session.waitForQuiescence()
      #expect(await session.subscriberCountForTest == 0)
    } catch {
      await session.stop()
      await session.waitForQuiescence()
      throw error
    }
  }

  @Test(arguments: [false, true])
  func `explicit prefix cannot be reused`(_ firstTimedOut: Bool) async throws {
    let (transport, session, clock) = try await Self.startedSession()
    do {
      let first = Task { try await session.runCliCommand("AF|get wifi.enabled") }
      do {
        try await waitUntil("first use owns the prefix") { await transport.sentData.count == 2 }
        if firstTimedOut {
          try await Self.expire(clock)
        } else {
          await transport.simulateReceive(Self.reply("AF|> 1"))
        }
        let result = await first.result
        if !firstTimedOut, case .failure = result { Issue.record("First prefix use should be usable") }
        if firstTimedOut, case .success = result { Issue.record("Missing first reply should time out") }
        let before = await transport.sentData.count

        await #expect {
          try await session.runCliCommand("AF|get wifi.ssid")
        } throws: { error in
          guard let error = error as? MeshCoreError, case .invalidInput = error else { return false }
          return true
        }

        #expect(await transport.sentData.count == before)
        let afterReuse = await transport.sentData.count
        let later = Task { try await session.runCliCommand("AG|get wifi.enabled") }
        do {
          try await waitUntil("a fresh prefix remains usable") { await transport.sentData.count == afterReuse + 1 }
          await transport.simulateReceive(Self.reply("AG|> 1"))
          #expect(try await later.value == "AG|> 1")
        } catch {
          await session.stop()
          _ = await later.result
          throw error
        }
      } catch {
        await session.stop()
        _ = await first.result
        throw error
      }
      await session.stop()
      await session.waitForQuiescence()
      #expect(await session.subscriberCountForTest == 0)
    } catch {
      await session.stop()
      await session.waitForQuiescence()
      throw error
    }
  }

  @Test(arguments: [false, true])
  func `timed out reply cannot certify next request`(_ nextIsPrefixed: Bool) async throws {
    let (transport, session, clock) = try await Self.startedSession()
    do {
      let timedOut = Task { try await session.runCliCommand("AA|get wifi.pwd") }
      try await waitUntil("timed out command should be sent") { await transport.sentData.count == 2 }
      try await Self.expire(clock)
      await #expect {
        try await timedOut.value
      } throws: { error in
        guard let error = error as? MeshCoreError, case .timeout = error else { return false }
        return true
      }
      let command = nextIsPrefixed ? "AB|get wifi.ssid" : "get wifi.enabled"
      let expected = nextIsPrefixed ? "AB|> configured" : "> 1"
      let next = Task { try await session.runCliCommand(command) }
      do {
        try await waitUntil("next CLI request owns its wire exchange") { await transport.sentData.count == 3 }
        await transport.simulateReceive(Self.reply("AA|> synthetic-private-value"))
        await transport.simulateReceive(Self.reply(expected))
        let actual = try await next.value
        let belongsToCurrentRequest = actual == expected
        #expect(belongsToCurrentRequest)
        let later = Task { try await session.runCliCommand("AC|get wifi.enabled") }
        do {
          try await waitUntil("a later actual command is submitted") { await transport.sentData.count == 4 }
          await transport.simulateReceive(Self.reply("AC|> 1"))
          #expect(try await later.value == "AC|> 1")
        } catch {
          await session.stop()
          _ = await later.result
          throw error
        }
      } catch {
        await session.stop()
        _ = await next.result
        throw error
      }
      await session.stop()
      await session.waitForQuiescence()
      #expect(await session.subscriberCountForTest == 0)
      #expect(await transport.isConnected == false)
    } catch {
      await session.stop()
      await session.waitForQuiescence()
      throw error
    }
  }

  private static func startedSession() async throws -> (MockTransport, MeshCoreSession, TestClock) {
    let transport = MockTransport()
    let clock = TestClock()
    let session = MeshCoreSession(
      transport: transport,
      configuration: SessionConfiguration(defaultTimeout: commandTimeout, clientIdentifier: "MCTst"),
      clock: clock
    )
    let start = Task { try await session.start() }
    do {
      try await waitUntil("appStart was physically sent") { await transport.sentData.count == 1 }
      await transport.simulateReceive(selfInfoPacket())
      try await start.value
      try #require(clock.sleeperCount == 0)
      return (transport, session, clock)
    } catch {
      await session.stop()
      _ = await start.result
      await session.waitForQuiescence()
      throw error
    }
  }

  private static func expire(_ clock: TestClock) async throws {
    try await waitUntil("command timeout should park on the test clock") { clock.sleeperCount == 1 }
    clock.advance(by: .seconds(commandTimeout))
  }

  private static func reply(_ text: String) -> Data {
    Data([ResponseCode.cliReply.rawValue]) + Data(text.utf8)
  }

  private static func selfInfoPacket() -> Data {
    var reply = Data([ResponseCode.selfInfo.rawValue, 1, 22, 22])
    reply.append(Data(repeating: 1, count: 32))
    reply.append(Data(repeating: 0, count: 12))
    for value: UInt32 in [915_000, 125_000] {
      reply.append(withUnsafeBytes(of: value.littleEndian) { Data($0) })
    }
    reply.append(contentsOf: [7, 5])
    return reply
  }
}
