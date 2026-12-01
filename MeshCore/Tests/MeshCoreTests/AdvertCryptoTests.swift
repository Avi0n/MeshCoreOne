#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
@testable import MeshCore
import Testing

@Suite("AdvertCrypto")
struct AdvertCryptoTests {
  private func makeSignedAdvert(
    using key: Curve25519.Signing.PrivateKey,
    appData: Data,
    signedAppData: Data? = nil
  ) throws -> Data {
    let publicKey = key.publicKey.rawRepresentation
    let timestamp = Data([0x01, 0x02, 0x03, 0x04])
    let message = publicKey + timestamp + (signedAppData ?? appData)
    let signature = try key.signature(for: message)
    return publicKey + timestamp + signature + appData
  }

  @Test
  func `valid advert signature verifies`() throws {
    let key = Curve25519.Signing.PrivateKey()
    let payload = try makeSignedAdvert(using: key, appData: Data([0x81, 0x41, 0x42]))

    #expect(AdvertCrypto.isValidSignature(advertPayload: payload))
  }

  @Test
  func `app data longer than maxAdvertSize signs only the first 32 bytes`() throws {
    let key = Curve25519.Signing.PrivateKey()
    let appData = Data(repeating: 0xAA, count: 40)
    let payload = try makeSignedAdvert(
      using: key,
      appData: appData,
      signedAppData: Data(appData.prefix(AdvertCrypto.maxAppDataSize))
    )

    #expect(AdvertCrypto.isValidSignature(advertPayload: payload))
  }

  @Test
  func `tampered advert signature fails verification`() throws {
    let key = Curve25519.Signing.PrivateKey()
    var payload = try makeSignedAdvert(using: key, appData: Data([0x81, 0x41, 0x42]))
    let signatureByteIndex = AdvertCrypto.publicKeySize + AdvertCrypto.timestampSize
    payload[signatureByteIndex] ^= 0xFF

    #expect(!AdvertCrypto.isValidSignature(advertPayload: payload))
  }

  @Test
  func `short advert payload fails verification`() {
    let tooShort = Data(repeating: 0x01, count: AdvertCrypto.publicKeySize + AdvertCrypto.timestampSize + AdvertCrypto.signatureSize - 1)

    #expect(!AdvertCrypto.isValidSignature(advertPayload: tooShort))
  }
}
