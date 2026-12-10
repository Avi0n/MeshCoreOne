import Foundation

/// Centralized redaction utility for logging sensitive data.
public enum LogRedaction {
  private static let maxUnredactedCommandLength = 40
  private static let passwordCommand = "password"
  private static let setCommand = "set"
  private static let redactedSetKeys: Set<String> = [
    "password",
    "guest.password",
    "wifi.pwd",
    "pin",
    "bridge.secret",
    "prv.key",
    "ro.password",
  ]

  /// Formats public key prefix as hex string.
  /// Public keys are not redacted since they're public.
  /// - Parameters:
  ///   - key: The public key data
  ///   - prefixLength: Number of bytes to include (default 6)
  /// - Returns: Hex string representation
  static func publicKeyHex(_ key: Data, prefixLength: Int = 6) -> String {
    key.prefix(prefixLength).map { String(format: "%02x", $0) }.joined()
  }

  /// Redacts a node/room name to first 3 chars + "***".
  /// - Parameter name: The node or room name
  /// - Returns: Redacted name
  static func nodeName(_ name: String) -> String {
    guard name.count > 3 else { return "***" }
    return String(name.prefix(3)) + "***"
  }

  /// Redacts secret values in CLI commands (passwords, PINs, bridge secrets, private keys).
  public static func cliCommand(_ command: String) -> String {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
    if parts.count >= 2, parts[0].lowercased() == passwordCommand {
      return "\(parts[0]) \(passwordPlaceholder)"
    }
    if parts.count >= 3,
       parts[0].lowercased() == setCommand,
       redactedSetKeys.contains(parts[1].lowercased()) {
      return "\(parts[0]) \(parts[1]) \(passwordPlaceholder)"
    }
    return command.count <= maxUnredactedCommandLength
      ? command
      : String(command.prefix(maxUnredactedCommandLength)) + "..."
  }

  /// Placeholder for password values that should never be logged.
  static let passwordPlaceholder = "[REDACTED]"
}
