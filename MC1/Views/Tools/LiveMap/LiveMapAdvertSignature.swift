import CryptoKit
import Foundation
import MC1Services

/// Verifies an advert's Ed25519 signature in the app. The radio logs each frame
/// before it checks the signature, so an unverified advert key is not trusted.
enum LiveMapAdvertSignature {
  /// Payload: public key, timestamp, signature, app data. The signed message is the
  /// public key, timestamp, and app data truncated to `maxAdvertDataSize`, as the firmware signs it.
  static func isValid(advertPayload payload: Data) -> Bool {
    let keySize = ProtocolLimits.publicKeySize
    let timestampEnd = keySize + ProtocolLimits.advertTimestampSize
    let signatureEnd = timestampEnd + ProtocolLimits.signatureSize
    guard payload.count >= signatureEnd else { return false }

    let bytes = Data(payload)
    let publicKeyBytes = bytes.prefix(keySize)
    let signature = bytes[timestampEnd..<signatureEnd]
    let appData = bytes[signatureEnd...].prefix(ProtocolLimits.maxAdvertDataSize)

    guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyBytes) else {
      return false
    }
    var message = Data(publicKeyBytes)
    message.append(bytes[keySize..<timestampEnd])
    message.append(appData)
    return publicKey.isValidSignature(signature, for: message)
  }
}
