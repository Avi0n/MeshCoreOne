import Foundation
import os
import OSLog

/// Validates URLs before fetching to prevent SSRF attacks via private network access.
/// Rejects non-HTTP(S) schemes, malware-listed domains, and private/reserved IPs.
enum URLSafetyChecker {
  private static let logger = Logger(subsystem: "com.mc1", category: "URLSafetyChecker")

  /// Hosts that bypass safety checks (known-safe CDN domains)
  private static let allowedHosts: Set<String> = [
    "media.giphy.com",
    "i.giphy.com"
  ]

  private static let dnsTimeoutSeconds: Duration = .seconds(5)
  private static let dnsQueueName = "com.mc1.url-safety.dns"
  private static let maxConcurrentDNSLookups = 4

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
    guard !host.isEmpty else {
      logger.warning("Rejected URL with empty host")
      return false
    }

    // Allow-listed hosts bypass SSRF and blocklist checks (known-safe CDN domains)
    if allowedHosts.contains(host) {
      return true
    }

    // If host is an IP literal, check directly
    if isPrivateOrReserved(host) {
      logger.warning("Rejected private/reserved IP: \(host)")
      return false
    }

    if await isBlockedHost(host) {
      logger.warning("Rejected malware-listed host: \(host)")
      return false
    }

    // Resolve DNS and check all addresses
    return await resolveAndCheck(host: host)
  }

  /// Checks whether an IP address string falls within private or reserved ranges.
  static func isPrivateOrReserved(_ address: String) -> Bool {
    var addr4 = in_addr()
    if inet_pton(AF_INET, address, &addr4) == 1 {
      return isPrivateIPv4(UInt32(bigEndian: addr4.s_addr))
    }

    var addr6 = in6_addr()
    if inet_pton(AF_INET6, address, &addr6) == 1 {
      let bytes = withUnsafeBytes(of: &addr6.__u6_addr.__u6_addr8) { Array($0) }
      return isPrivateIPv6(bytes)
    }

    // Not a valid IP literal — not private (will be resolved via DNS)
    return false
  }

  // MARK: - Private IP Range Checks

  /// Checks whether a parsed IPv4 address falls within private or reserved ranges.
  private static func isPrivateIPv4(_ ip: UInt32) -> Bool {
    if ip == 0 { return true } // 0.0.0.0
    if ip >> 24 == 127 { return true } // 127.0.0.0/8
    if ip >> 24 == 10 { return true } // 10.0.0.0/8
    if ip >> 20 == 0xAC1 { return true } // 172.16.0.0/12
    if ip >> 16 == 0xC0A8 { return true } // 192.168.0.0/16
    if ip >> 16 == 0xA9FE { return true } // 169.254.0.0/16 (link-local)
    if ip >> 28 == 0xE { return true } // 224.0.0.0/4 (multicast)
    if ip >> 28 == 0xF { return true } // 240.0.0.0/4 (reserved)
    return false
  }

  /// Checks whether a parsed IPv6 address falls within private or reserved ranges.
  private static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
    if bytes.allSatisfy({ $0 == 0 }) { return true } // ::
    if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes.last == 1 { return true } // ::1
    if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10
    if (bytes[0] & 0xFE) == 0xFC { return true } // fc00::/7
    // IPv4-mapped: check the embedded IPv4 address
    if bytes[0...9].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
      let mapped = String(format: "%d.%d.%d.%d", bytes[12], bytes[13], bytes[14], bytes[15])
      return isPrivateOrReserved(mapped)
    }
    if bytes[0] == 0xFF { return true } // ff00::/8
    return false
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

  /// Synchronous DNS resolution + private IP check (runs on detached task).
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

    var current: UnsafeMutablePointer<addrinfo>? = addrList
    while let info = current {
      let address = extractAddress(from: info.pointee)
      if let address, isPrivateOrReserved(address) {
        return false
      }
      current = info.pointee.ai_next
    }

    return true
  }

  /// Extracts a human-readable IP address string from an addrinfo struct.
  private static func extractAddress(from info: addrinfo) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))

    switch info.ai_family {
    case AF_INET:
      var addr = info.ai_addr!.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
      inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
      return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }

    case AF_INET6:
      var addr = info.ai_addr!.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
      inet_ntop(AF_INET6, &addr.sin6_addr, &buffer, socklen_t(INET6_ADDRSTRLEN))
      return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }

    default:
      return nil
    }
  }
}
