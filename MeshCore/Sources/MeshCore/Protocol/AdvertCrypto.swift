#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

public enum AdvertCrypto {
  public static let publicKeySize = 32
  public static let timestampSize = 4
  public static let signatureSize = 64
  /// App data bytes an advert signature covers; firmware truncates longer app data.
  public static let maxAppDataSize = 32

  /// Verifies an advert payload's Ed25519 signature over `publicKey + timestamp + appData.prefix(maxAppDataSize)`.
  public static func isValidSignature(advertPayload payload: Data) -> Bool {
    let timestampEnd = publicKeySize + timestampSize
    let signatureEnd = timestampEnd + signatureSize
    guard payload.count >= signatureEnd else { return false }

    let bytes = Data(payload)
    let publicKeyBytes = bytes.prefix(publicKeySize)
    let signature = bytes[timestampEnd..<signatureEnd]
    let appData = bytes[signatureEnd...].prefix(maxAppDataSize)

    guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyBytes) else {
      return false
    }
    var message = Data(publicKeyBytes)
    message.append(bytes[publicKeySize..<timestampEnd])
    message.append(appData)
    return publicKey.isValidSignature(signature, for: message)
  }
}
