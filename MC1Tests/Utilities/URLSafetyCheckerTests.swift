import Foundation
@testable import MC1
import os
import Testing

@Suite(.serialized)
struct URLSafetyCheckerTests {
  // MARK: - Scheme Validation

  @Test
  func `Allows HTTPS URLs`() async throws {
    let url = try #require(URL(string: "https://example.com/page"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(result, "HTTPS should be allowed")
  }

  @Test
  func `Allows HTTP URLs`() async throws {
    let url = try #require(URL(string: "http://example.com/page"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(result, "HTTP should be allowed")
  }

  @Test
  func `Rejects FTP scheme`() async throws {
    let url = try #require(URL(string: "ftp://example.com/file"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "FTP should be rejected")
  }

  @Test
  func `Rejects file scheme`() async throws {
    let url = try #require(URL(string: "file:///etc/passwd"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "file:// should be rejected")
  }

  @Test
  func `Rejects javascript scheme`() async throws {
    let url = try #require(URL(string: "javascript:alert(1)"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "javascript: should be rejected")
  }

  // MARK: - Host Validation

  @Test
  func `Rejects URL with no host`() async throws {
    let url = try #require(URL(string: "https://"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "URL with no host should be rejected")
  }

  // MARK: - Allow-listed Hosts

  @Test
  func `Allows media.giphy.com`() async throws {
    let url = try #require(URL(string: "https://media.giphy.com/media/abc123/giphy.gif"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(result, "media.giphy.com should be allow-listed")
  }

  @Test
  func `Allows i.giphy.com`() async throws {
    let url = try #require(URL(string: "https://i.giphy.com/media/abc123/giphy.gif"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(result, "i.giphy.com should be allow-listed")
  }

  // MARK: - Private/Reserved IP Detection (IPv4)

  @Test
  func `Detects loopback 127.0.0.1`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("127.0.0.1"))
  }

  @Test
  func `Detects loopback 127.255.255.255`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("127.255.255.255"))
  }

  @Test
  func `Detects 10.0.0.0/8`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("10.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("10.255.255.255"))
  }

  @Test
  func `Detects 172.16.0.0/12`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("172.16.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("172.31.255.255"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("172.32.0.1"), "172.32.x.x is public")
  }

  @Test
  func `Detects 192.168.0.0/16`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("192.168.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("192.168.255.255"))
  }

  @Test
  func `Detects link-local 169.254.0.0/16`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("169.254.1.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("169.254.169.254"), "AWS metadata endpoint")
  }

  @Test
  func `Detects 0.0.0.0`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("0.0.0.0"))
    #expect(URLSafetyChecker.isPrivateOrReserved("0.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("0.255.255.255"))
  }

  @Test
  func `Detects CGNAT 100.64.0.0/10 boundaries`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("100.64.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("100.127.255.254"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("100.63.255.255"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("100.128.0.1"))
  }

  @Test
  func `Detects IANA non-global IPv4 blocks`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("192.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("192.0.2.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("198.18.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("198.19.255.254"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("198.20.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("198.51.100.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("203.0.113.1"))
  }

  @Test
  func `Detects multicast 224.0.0.0/4`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("224.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("239.255.255.255"))
  }

  @Test
  func `Detects reserved 240.0.0.0/4`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("240.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("255.255.255.254"))
  }

  @Test
  func `Allows public IPv4 addresses`() {
    #expect(!URLSafetyChecker.isPrivateOrReserved("8.8.8.8"), "Google DNS is public")
    #expect(!URLSafetyChecker.isPrivateOrReserved("1.1.1.1"), "Cloudflare DNS is public")
    #expect(!URLSafetyChecker.isPrivateOrReserved("93.184.216.34"), "example.com is public")
  }

  // MARK: - Private/Reserved IP Detection (IPv6)

  @Test
  func `Detects IPv6 loopback ::1`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("::1"))
  }

  @Test
  func `Detects IPv6 unspecified ::`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("::"))
  }

  @Test
  func `Detects IPv4-compatible and IPv4-translated IPv6 ranges`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("::127.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("::192.168.1.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("::8.8.8.8"))
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:0:127.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:0:8.8.8.8"))
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:100.64.0.1"))
  }

  @Test
  func `Detects NAT64 and 6to4 private vs public embedded IPv4`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("64:ff9b::127.0.0.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("64:ff9b::192.168.1.1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("64:ff9b::100.64.0.1"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("64:ff9b::93.184.216.34"))
    #expect(URLSafetyChecker.isPrivateOrReserved("64:ff9b:1::93.184.216.34"))
    #expect(URLSafetyChecker.isPrivateOrReserved("2002:7f00:0001::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("2002:c0a8:0101::1"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("2002:0808:0808::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("fec0::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("100::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("2001:db8::1"))
  }

  @Test
  func `Detects bracketed and zone-scoped IPv6 literals`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("[::1]"))
    #expect(URLSafetyChecker.isPrivateOrReserved("[fe80::1%en0]"))
    #expect(URLSafetyChecker.isPrivateOrReserved("fe80::1%en0"))
  }

  @Test
  func `Detects IPv6 link-local fe80::`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("fe80::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("fe80::abcd:ef01:2345:6789"))
  }

  @Test
  func `Detects IPv6 unique local fc00::/7`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("fc00::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("fd00::1"))
  }

  @Test
  func `Detects IPv4-mapped IPv6 addresses`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:127.0.0.1"), "Mapped loopback")
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:192.168.1.1"), "Mapped private")
    #expect(URLSafetyChecker.isPrivateOrReserved("::ffff:10.0.0.1"), "Mapped 10.x private")
    #expect(!URLSafetyChecker.isPrivateOrReserved("::ffff:8.8.8.8"), "Mapped public should pass")
  }

  @Test
  func `Detects IPv6 multicast ff00::/8`() {
    #expect(URLSafetyChecker.isPrivateOrReserved("ff02::1"))
    #expect(URLSafetyChecker.isPrivateOrReserved("ff05::2"))
  }

  @Test
  func `Allows public IPv6 addresses`() {
    #expect(!URLSafetyChecker.isPrivateOrReserved("2001:4860:4860::8888"), "Google DNS v6")
    #expect(!URLSafetyChecker.isPrivateOrReserved("2606:4700:4700::1111"), "Cloudflare v6")
  }

  // MARK: - Non-IP Hostnames

  @Test
  func `Non-IP strings are not private`() {
    #expect(!URLSafetyChecker.isPrivateOrReserved("example.com"))
    #expect(!URLSafetyChecker.isPrivateOrReserved("localhost"))
  }

  // MARK: - IP Literal URLs

  @Test
  func `Rejects URL with private IP literal`() async throws {
    let url = try #require(URL(string: "http://192.168.1.1/admin"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "Private IP URL should be rejected")
  }

  @Test
  func `Rejects URL with loopback IP literal`() async throws {
    let url = try #require(URL(string: "http://127.0.0.1:8080/api"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "Loopback IP URL should be rejected")
  }

  @Test
  func `Rejects metadata endpoint`() async throws {
    let url = try #require(URL(string: "http://169.254.169.254/latest/meta-data/"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "AWS metadata endpoint should be rejected")
  }

  @Test
  func `Rejects private IP with port`() async throws {
    let url = try #require(URL(string: "http://10.0.0.1:3000/api"))
    let result = await URLSafetyChecker.isSafe(url)
    #expect(!result, "Private IP with port should be rejected")
  }

  @Test
  func `Rejects normalized malware hosts including uppercase, trailing dot, and percent encoded`() async throws {
    let blocked = Set(["blocked-host.example"])
    let check: @Sendable (String) async -> Bool = { blocked.contains($0) }

    let upperURL = try #require(URL(string: "https://BLOCKED-HOST.EXAMPLE./payload"))
    let encodedURL = try #require(URL(string: "https://%62locked-host.example/payload"))
    let dotsURL = try #require(URL(string: "https://.../path"))

    #expect(await !URLSafetyChecker.isSafe(upperURL, isBlockedHost: check))
    #expect(await !URLSafetyChecker.isSafe(encodedURL, isBlockedHost: check))
    #expect(await !URLSafetyChecker.isSafe(dotsURL, isBlockedHost: check))
  }

  @Test
  func `Handles IPv6 URLs, zone IDs, embedded NUL bytes, and non-canonical IPv4`() async throws {
    let publicV6 = try #require(URL(string: "https://[2606:4700:4700::1111]/"))
    let zoneV6 = try #require(URL(string: "https://[fe80::1%25en0]/"))
    let nulHost = try #require(URL(string: "https://blocked-host.example%00.safe.test/"))
    let blocked = Set(["blocked-host.example"])
    let check: @Sendable (String) async -> Bool = { blocked.contains($0) }

    #expect(await URLSafetyChecker.isSafe(publicV6, isBlockedHost: { _ in false }))
    #expect(await !URLSafetyChecker.isSafe(zoneV6, isBlockedHost: { _ in false }))
    #expect(await !URLSafetyChecker.isSafe(nulHost, isBlockedHost: check))

    let shorthand = try #require(URL(string: "http://127.1/"))
    let decimal = try #require(URL(string: "http://2130706433/"))
    #expect(await !URLSafetyChecker.isSafe(shorthand, isBlockedHost: { _ in false }))
    #expect(await !URLSafetyChecker.isSafe(decimal, isBlockedHost: { _ in false }))
  }

  @Test
  func `DNS timeout returns false promptly without waiting for blocked resolver`() async {
    let workerEntered = OSAllocatedUnfairLock(initialState: false)
    let releaseGate = DispatchSemaphore(value: 0)
    let finished = AsyncStream<Void>.makeStream()
    defer { releaseGate.signal() }

    let start = ContinuousClock.now
    let safe = await URLSafetyChecker.resolveAndCheck(
      host: "slow-dns.example",
      timeout: .milliseconds(50),
      resolver: { _ in
        workerEntered.withLock { $0 = true }
        releaseGate.wait()
        finished.continuation.finish()
        return true
      }
    )
    let elapsed = start.duration(to: .now)
    #expect(!safe)
    #expect(elapsed < .seconds(1))
    releaseGate.signal()
    if workerEntered.withLock({ $0 }) {
      for await _ in finished.stream {}
    }
  }

  @Test
  func `DNS task cancellation returns false promptly without waiting for blocked resolver`() async throws {
    let entered = OSAllocatedUnfairLock(initialState: false)
    let releaseGate = DispatchSemaphore(value: 0)
    let finished = AsyncStream<Void>.makeStream()
    defer { releaseGate.signal() }

    let start = ContinuousClock.now
    let task = Task {
      await URLSafetyChecker.resolveAndCheck(
        host: "cancel-dns.example",
        timeout: .seconds(5),
        resolver: { _ in
          entered.withLock { $0 = true }
          releaseGate.wait()
          finished.continuation.finish()
          return true
        }
      )
    }
    try await waitUntil("DNS resolver worker entered") { entered.withLock { $0 } }
    task.cancel()
    let safe = await task.value
    let elapsed = start.duration(to: .now)
    #expect(!safe)
    #expect(elapsed < .seconds(1))
    releaseGate.signal()
    for await _ in finished.stream {}
  }

  @Test
  func `Timed-out queued DNS lookups skip calling resolver`() async {
    let invocations = OSAllocatedUnfairLock(initialState: 0)
    let enteredCount = OSAllocatedUnfairLock(initialState: 0)
    let finishedCount = OSAllocatedUnfairLock(initialState: 0)
    let releaseGate = DispatchSemaphore(value: 0)
    let allFinished = AsyncStream<Void>.makeStream()
    defer {
      for _ in 0..<4 {
        releaseGate.signal()
      }
    }

    await withTaskGroup(of: Void.self) { group in
      for idx in 0..<4 {
        group.addTask {
          _ = await URLSafetyChecker.resolveAndCheck(
            host: "busy-\(idx).example",
            timeout: .seconds(10),
            resolver: { _ in
              enteredCount.withLock { $0 += 1 }
              releaseGate.wait()
              let completed = finishedCount.withLock { count -> Int in
                count += 1
                return count
              }
              if completed == 4 {
                allFinished.continuation.finish()
              }
              return true
            }
          )
        }
      }
      try? await waitUntil("all 4 DNS slots are occupied") {
        enteredCount.withLock { $0 } == 4
      }
      let queuedResult = await URLSafetyChecker.resolveAndCheck(
        host: "queued.example",
        timeout: .milliseconds(50),
        resolver: { _ in
          invocations.withLock { $0 += 1 }
          return true
        }
      )
      #expect(!queuedResult)
      for _ in 0..<4 {
        releaseGate.signal()
      }
    }

    for await _ in allFinished.stream {}
    _ = await URLSafetyChecker.resolveAndCheck(
      host: "drain-check.example",
      timeout: .seconds(5),
      resolver: { _ in true }
    )
    #expect(invocations.withLock { $0 } == 0)
  }
}
