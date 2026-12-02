import Foundation
import MeshCore

public enum RemoteFloodFallback {
  public static let defaultEnabled = true

  /// `UserDefaults.bool(forKey:)` is false when the key is absent, so a missing key stays on.
  public static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
    let key = AppStorageKey.remoteFloodFallback.rawValue
    guard defaults.object(forKey: key) != nil else { return defaultEnabled }
    return defaults.bool(forKey: key)
  }

  /// True when `error` indicates a mesh/RF timeout (rather than cancellation, preemption, or auth rejection).
  public static func isMeshTimeout(_ error: Error) -> Bool {
    if error is TimeoutError { return true }
    if case .timeout = error as? RemoteNodeError { return true }
    if case .timeout = error as? MeshCoreError { return true }
    if case .timeout = error as? BinaryProtocolError { return true }
    if case let .sessionError(inner) = error as? RemoteNodeError, case .timeout = inner {
      return true
    }
    if case let .sessionError(inner) = error as? BinaryProtocolError, case .timeout = inner {
      return true
    }
    return false
  }
}
