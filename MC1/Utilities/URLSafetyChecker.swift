import Foundation
import os
import OSLog

/// Validates URLs before fetching to prevent SSRF attacks via private network access.
/// Rejects non-HTTP(S) schemes, malware-listed domains, and private/reserved IPs.
enum URLSafetyChecker {
  private struct IPv4CIDR: Sendable {
    let network: UInt32
    let mask: UInt32

    func contains(_ ip: UInt32) -> Bool {
      (ip & mask) == network
    }
  }

  private enum IPLiteral {
    case ipv4(UInt32)
    case ipv6([UInt8])
  }

  private static let logger = Logger(subsystem: "com.mc1", category: "URLSafetyChecker")

  /// Hosts that bypass safety checks (known-safe CDN domains)
  private static let allowedHosts: Set<String> = [
    "media.giphy.com",
    "i.giphy.com"
  ]

  private static let dnsTimeoutSeconds: Duration = .seconds(5)
  private static let dnsQueueName = "com.mc1.url-safety.dns"
  private static let maxConcurrentDNSLookups = 4

  private static let maxASCIIControlOrSpace: UInt8 = 0x20
  private static let asciiDeleteByte: UInt8 = 0x7F
  private static let ipv6ByteCount = 16
  private static let ipv4MappedOffset = 12
  private static let sixToFourIPv4Offset = 2
  private static let ipv4UnspecifiedLength = 12
  private static let ipv4TranslatedZeroPrefixLength = 8
  private static let ipv4MappedZeroPrefixLength = 10

  private static let ulaMask: UInt8 = 0xFE
  private static let ulaPrefix: UInt8 = 0xFC
  private static let linkSiteMask: UInt8 = 0xC0
  private static let linkLocalPrefixByte0: UInt8 = 0xFE
  private static let linkLocalPrefixByte1: UInt8 = 0x80
  private static let siteLocalPrefixByte1: UInt8 = 0xC0
  private static let multicastPrefixByte0: UInt8 = 0xFF
  private static let mappedSentinelByte: UInt8 = 0xFF
  private static let sixToFourPrefixBytes: (UInt8, UInt8) = (0x20, 0x02)

  private static let nat64LocalUsePrefix: [UInt8] = [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01]
  private static let nat64WellKnownPrefix: [UInt8] = [
    0x00, 0x64, 0xFF, 0x9B, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
  ]
  private static let discardOnlyPrefix: [UInt8] = [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
  private static let documentationIPv6Prefix: [UInt8] = [0x20, 0x01, 0x0D, 0xB8]

  private static let reservedIPv4Ranges: [IPv4CIDR] = [
    IPv4CIDR(network: 0x0000_0000, mask: 0xFF00_0000), // 0.0.0.0/8
    IPv4CIDR(network: 0x0A00_0000, mask: 0xFF00_0000), // 10.0.0.0/8
    IPv4CIDR(network: 0x6440_0000, mask: 0xFFC0_0000), // 100.64.0.0/10 (CGNAT / Tailscale)
    IPv4CIDR(network: 0x7F00_0000, mask: 0xFF00_0000), // 127.0.0.0/8
    IPv4CIDR(network: 0xA9FE_0000, mask: 0xFFFF_0000), // 169.254.0.0/16
    IPv4CIDR(network: 0xAC10_0000, mask: 0xFFF0_0000), // 172.16.0.0/12
    IPv4CIDR(network: 0xC000_0000, mask: 0xFFFF_FF00), // 192.0.0.0/24
    IPv4CIDR(network: 0xC000_0200, mask: 0xFFFF_FF00), // 192.0.2.0/24
    IPv4CIDR(network: 0xC0A8_0000, mask: 0xFFFF_0000), // 192.168.0.0/16
    IPv4CIDR(network: 0xC612_0000, mask: 0xFFFE_0000), // 198.18.0.0/15
    IPv4CIDR(network: 0xC633_6400, mask: 0xFFFF_FF00), // 198.51.100.0/24
    IPv4CIDR(network: 0xCB00_7100, mask: 0xFFFF_FF00), // 203.0.113.0/24
    IPv4CIDR(network: 0xE000_0000, mask: 0xF000_0000), // 224.0.0.0/4
    IPv4CIDR(network: 0xF000_0000, mask: 0xF000_0000) // 240.0.0.0/4
  ]

  private static let dnsQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = dnsQueueName
    queue.qualityOfService = .utility
    queue.maxConcurrentOperationCount = maxConcurrentDNSLookups
    return queue
  }()

  private enum DNSResolutionState: Sendable {
    case pending
    case waiting(CheckedContinuation<Bool, Never>)
    case completed(Bool)
  }

  // MARK: - Public API

  /// Returns `true` if the URL is safe to fetch, `false` otherwise.
  /// Fails closed: DNS failure or timeout returns `false`.
  static func isSafe(
    _ url: URL,
    isBlockedHost: @escaping @Sendable (String) async -> Bool = { await MalwareDomainFilter.shared.isBlocked($0) }
  ) async -> Bool {
    // Only allow HTTP(S)
    guard let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https" else {
      logger.warning("Rejected non-HTTP(S) scheme: \(url.scheme ?? "nil")")
      return false
    }

    // Must have a host
    guard let rawHost = url.host(percentEncoded: false) else {
      logger.warning("Rejected URL with no host")
      return false
    }
    let host = MalwareDomainFilter.normalizeHost(rawHost)
    guard !host.isEmpty,
          !host.utf8.contains(where: { $0 <= Self.maxASCIIControlOrSpace || $0 == Self.asciiDeleteByte }),
          !host.contains("%") else {
      logger.warning("Rejected malformed or empty host")
      return false
    }

    let lookupHost = stripIPv6Brackets(host)
    guard !lookupHost.isEmpty else {
      logger.warning("Rejected empty host")
      return false
    }

    // Allow-listed hosts bypass SSRF and blocklist checks (known-safe CDN domains)
    if allowedHosts.contains(lookupHost) {
      return true
    }

    if let literal = parseIPLiteral(lookupHost) {
      if isPrivateLiteral(literal) {
        logger.warning("Rejected private/reserved IP: \(lookupHost)")
        return false
      }
      if await isBlockedHost(lookupHost) {
        logger.warning("Rejected malware-listed host: \(lookupHost)")
        return false
      }
      return true
    }

    if await isBlockedHost(lookupHost) {
      logger.warning("Rejected malware-listed host: \(lookupHost)")
      return false
    }

    // Resolve DNS and check all addresses
    return await resolveAndCheck(host: lookupHost)
  }

  /// Checks whether an IP address string falls within private or reserved ranges.
  static func isPrivateOrReserved(_ address: String) -> Bool {
    let unbracketed = stripIPv6Brackets(address)
    let withoutZone = if let zoneIndex = unbracketed.firstIndex(of: "%") {
      String(unbracketed[..<zoneIndex])
    } else {
      unbracketed
    }
    guard let literal = parseIPLiteral(withoutZone) else {
      return false
    }
    return isPrivateLiteral(literal)
  }

  // MARK: - Private IP Range Checks

  private static func stripIPv6Brackets(_ host: String) -> String {
    guard host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 else {
      return host
    }
    return String(host.dropFirst().dropLast())
  }

  private static func parseIPLiteral(_ address: String) -> IPLiteral? {
    var addr4 = in_addr()
    if inet_pton(AF_INET, address, &addr4) == 1 {
      return .ipv4(UInt32(bigEndian: addr4.s_addr))
    }

    var addr6 = in6_addr()
    if inet_pton(AF_INET6, address, &addr6) == 1 {
      let bytes = withUnsafeBytes(of: &addr6.__u6_addr.__u6_addr8) { Array($0) }
      return .ipv6(bytes)
    }

    return nil
  }

  private static func isPrivateLiteral(_ literal: IPLiteral) -> Bool {
    switch literal {
    case let .ipv4(ip):
      isPrivateIPv4(ip)
    case let .ipv6(bytes):
      isPrivateIPv6(bytes)
    }
  }

  /// Checks whether a parsed IPv4 address falls within private or reserved ranges.
  private static func isPrivateIPv4(_ ip: UInt32) -> Bool {
    reservedIPv4Ranges.contains { $0.contains(ip) }
  }

  /// Checks whether a parsed IPv6 address falls within private or reserved ranges.
  private static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == ipv6ByteCount else { return true }

    // ::/96 covers ::, ::1, and deprecated IPv4-compatible addresses.
    if bytes[0..<ipv4UnspecifiedLength].allSatisfy({ $0 == 0 }) { return true }

    // ::ffff:0:0:0/96 (IPv4-translated).
    if bytes[0..<ipv4TranslatedZeroPrefixLength].allSatisfy({ $0 == 0 }),
       bytes[8] == mappedSentinelByte,
       bytes[9] == mappedSentinelByte,
       bytes[10] == 0,
       bytes[11] == 0 {
      return true
    }

    if bytes.starts(with: nat64LocalUsePrefix) { return true }
    if bytes.starts(with: discardOnlyPrefix) { return true }
    if bytes.starts(with: documentationIPv6Prefix) { return true }
    if (bytes[0] & ulaMask) == ulaPrefix { return true }
    if bytes[0] == linkLocalPrefixByte0, (bytes[1] & linkSiteMask) == linkLocalPrefixByte1 { return true }
    if bytes[0] == linkLocalPrefixByte0, (bytes[1] & linkSiteMask) == siteLocalPrefixByte1 { return true }
    if bytes[0] == multicastPrefixByte0 { return true }

    // ::ffff:0:0/96 (IPv4-mapped): inspect embedded IPv4 in bytes 12..15.
    if bytes[0..<ipv4MappedZeroPrefixLength].allSatisfy({ $0 == 0 }),
       bytes[10] == mappedSentinelByte,
       bytes[11] == mappedSentinelByte {
      return isPrivateIPv4(embeddedIPv4(bytes, offset: ipv4MappedOffset))
    }

    // 64:ff9b::/96 (well-known NAT64 / DNS64): preserve public IPv4 sites on IPv6-only cellular networks.
    if bytes.starts(with: nat64WellKnownPrefix) {
      return isPrivateIPv4(embeddedIPv4(bytes, offset: ipv4MappedOffset))
    }

    // 2002::/16 (6to4): inspect embedded IPv4 in bytes 2..5.
    if bytes[0] == sixToFourPrefixBytes.0, bytes[1] == sixToFourPrefixBytes.1 {
      return isPrivateIPv4(embeddedIPv4(bytes, offset: sixToFourIPv4Offset))
    }

    return false
  }

  private static func embeddedIPv4(_ bytes: [UInt8], offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }

  // MARK: - DNS Resolution

  /// Resolves the host via DNS on a bounded GCD queue so blocking `getaddrinfo`
  /// never starves Swift's cooperative pool and timeout/cancellation return promptly.
  static func resolveAndCheck(
    host: String,
    timeout: Duration = dnsTimeoutSeconds,
    resolver: @escaping @Sendable (String) -> Bool = resolveDNS
  ) async -> Bool {
    guard !Task.isCancelled else { return false }

    let state = OSAllocatedUnfairLock(initialState: DNSResolutionState.pending)
    let finish: @Sendable (Bool) -> Void = { result in
      let continuation = state.withLock { current -> CheckedContinuation<Bool, Never>? in
        switch current {
        case .pending:
          current = .completed(result)
          return nil
        case let .waiting(continuation):
          current = .completed(result)
          return continuation
        case .completed:
          return nil
        }
      }
      continuation?.resume(returning: result)
    }

    let timeoutTask = Task {
      do {
        try await Task.sleep(for: timeout)
        logger.warning("DNS resolution timed out for \(host)")
        finish(false)
      } catch {}
    }
    defer { timeoutTask.cancel() }

    dnsQueue.addOperation {
      let alreadySettled = state.withLock { current in
        if case .completed = current { return true }
        return false
      }
      guard !alreadySettled else { return }
      finish(resolver(host))
    }

    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        let completedResult = state.withLock { current -> Bool? in
          switch current {
          case .pending:
            current = .waiting(continuation)
            return nil
          case let .completed(result):
            return result
          case .waiting:
            return false
          }
        }
        if let completedResult {
          continuation.resume(returning: completedResult)
        }
      }
    } onCancel: {
      finish(false)
    }
  }

  /// Synchronous DNS resolution + private IP check (runs on bounded queue).
  private static func resolveDNS(host: String) -> Bool {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM

    var result: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, nil, &hints, &result)
    guard status == 0, let addrList = result else {
      return false
    }
    defer { freeaddrinfo(addrList) }

    var sawRecognizedAddress = false
    var current: UnsafeMutablePointer<addrinfo>? = addrList
    while let info = current {
      guard let aiAddr = info.pointee.ai_addr else {
        return false
      }

      switch info.pointee.ai_family {
      case AF_INET:
        let addr = aiAddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        if isPrivateIPv4(UInt32(bigEndian: addr.sin_addr.s_addr)) {
          return false
        }
        sawRecognizedAddress = true

      case AF_INET6:
        var addr6 = aiAddr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
        let bytes = withUnsafeBytes(of: &addr6.sin6_addr.__u6_addr.__u6_addr8) { Array($0) }
        if isPrivateIPv6(bytes) {
          return false
        }
        sawRecognizedAddress = true

      default:
        return false
      }

      current = info.pointee.ai_next
    }

    return sawRecognizedAddress
  }
}
