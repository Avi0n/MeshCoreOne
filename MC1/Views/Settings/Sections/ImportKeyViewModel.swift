import MC1Services
import SwiftUI

@Observable
@MainActor
final class ImportKeyViewModel {
  var hexInput = ""
  var isImporting = false
  var showingReplaceAlert = false
  var errorMessage: String?
  var successTrigger = 0

  private var validatedKeyData: Data?

  /// Restricts the pasted key text to hex digits.
  func sanitizeInput(_ newValue: String) {
    let filtered = IdentityImportOutcome.filteredHex(newValue)
    if filtered != newValue {
      hexInput = filtered
    }
  }

  func validateAndConfirm() {
    // Parse hex and validate length
    guard let keyData = Data(hexString: hexInput),
          keyData.count == ProtocolLimits.privateKeySize else {
      errorMessage = L10n.Settings.ImportKey.Error.invalidHex
      return
    }

    // Validate Ed25519 clamping
    do {
      try KeyGenerationService.validateExpandedKey(keyData)
    } catch {
      errorMessage = L10n.Settings.ImportKey.Error.invalidKey
      return
    }

    validatedKeyData = keyData
    showingReplaceAlert = true
  }

  // MARK: - Dependencies

  private var importIdentityHandler: (@MainActor (Data) async throws -> Void)?

  func configure(importIdentity: @escaping @MainActor (Data) async throws -> Void) {
    importIdentityHandler = importIdentity
  }

  func importKey() async -> IdentityImportOutcome {
    guard !isImporting, let keyData = validatedKeyData else { return .failed }
    return await IdentityImportOutcome.perform(
      keyData: keyData,
      using: importIdentityHandler,
      setBusy: { self.isImporting = $0 },
      onSuccess: { self.successTrigger += 1 },
      onError: { self.errorMessage = $0 }
    )
  }
}
