import Foundation
import MC1Services
import MeshCore

enum IdentityImportOutcome: Equatable {
  case imported
  case interrupted(IdentityImportRecovery, keyHex: String)
  case failed

  @MainActor
  static func perform(
    keyData: Data,
    using handler: (@MainActor (Data) async throws -> Void)?,
    setBusy: @MainActor (Bool) -> Void,
    onSuccess: @MainActor () -> Void,
    onError: @MainActor (String) -> Void
  ) async -> IdentityImportOutcome {
    guard let handler else { return .failed }
    setBusy(true)
    defer { setBusy(false) }
    do {
      try await handler(keyData)
      onSuccess()
      return .imported
    } catch let interrupted as IdentityImportRecoveryRequired {
      return .interrupted(interrupted.recovery, keyHex: keyData.uppercaseHexString())
    } catch is CancellationError where Task.isCancelled {
      return .failed
    } catch {
      onError(errorMessage(for: error))
      return .failed
    }
  }

  static func filteredHex(_ value: String) -> String {
    String(value.uppercased().filter { $0.isASCII && $0.isHexDigit })
  }

  private static func errorMessage(for error: Error) -> String {
    let meshError: MeshCoreError? = if let mesh = error as? MeshCoreError {
      mesh
    } else if case let .sessionError(mesh) = error as? SettingsServiceError {
      mesh
    } else {
      nil
    }
    switch meshError {
    case .featureDisabled:
      return L10n.Settings.RegenerateIdentity.Error.featureDisabled
    case .deviceError:
      return L10n.Settings.RegenerateIdentity.Error.deviceRejected
    default:
      return error.userFacingMessage
    }
  }
}
