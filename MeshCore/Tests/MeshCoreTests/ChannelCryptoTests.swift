// Copyright (C) 2025-2026 Avi0n and contributors
// SPDX-License-Identifier: GPL-3.0-only

import CommonCrypto
import CryptoKit
import Foundation
@testable import MeshCore
import Testing

@Suite("ChannelCrypto")
struct ChannelCryptoTests {
  /// Test channel secret (16 bytes)
  private let testSecret = Data([
    0x8B, 0x33, 0x87, 0xE9, 0xC5, 0xCD, 0xEA, 0x6A,
    0xC9, 0xE5, 0xED, 0xBA, 0xA1, 0x15, 0xCD, 0x72
  ])

  // MARK: - Helper: Encrypt for testing

  /// Encrypt data using AES-128 ECB (for creating test vectors)
  private func encryptAES128ECB(plaintext: Data, key: Data) -> Data? {
    guard key.count == kCCKeySizeAES128 else { return nil }

    // Pad to block size
    let paddedLength = ((plaintext.count + kCCBlockSizeAES128 - 1) / kCCBlockSizeAES128) * kCCBlockSizeAES128
    var padded = plaintext
    while padded.count < paddedLength {
      padded.append(0)
    }

    var encrypted = Data(count: paddedLength)
    var numBytesEncrypted: size_t = 0

    let status = encrypted.withUnsafeMutableBytes { encryptedPtr in
      padded.withUnsafeBytes { plaintextPtr in
        key.withUnsafeBytes { keyPtr in
          CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode),
            keyPtr.baseAddress, kCCKeySizeAES128,
            nil,
            plaintextPtr.baseAddress, paddedLength,
            encryptedPtr.baseAddress, paddedLength,
            &numBytesEncrypted
          )
        }
      }
    }

    guard status == kCCSuccess else { return nil }
    return Data(encrypted.prefix(numBytesEncrypted))
  }

  /// Compute truncated HMAC-SHA256 (2 bytes)
  private func computeMAC(data: Data, key: Data) -> Data {
    let symmetricKey = SymmetricKey(data: key)
    let mac = HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey)
    return Data(mac.prefix(ChannelCrypto.macSize))
  }

  /// Create an encrypted channel payload for testing
  private func createEncryptedPayload(timestamp: UInt32, txtType: UInt8 = 0, message: String, secret: Data) -> Data? {
    // Build plaintext: [timestamp: 4B] [txt_type: 1B] [message bytes]
    var plaintext = Data()
    var ts = timestamp.littleEndian
    plaintext.append(Data(bytes: &ts, count: 4))
    plaintext.append(txtType)
    plaintext.append(Data(message.utf8))

    // Encrypt
    guard let ciphertext = encryptAES128ECB(plaintext: plaintext, key: secret) else {
      return nil
    }

    // Compute MAC over ciphertext
    let mac = computeMAC(data: ciphertext, key: secret)

    // Return: [MAC: 2B] [ciphertext]
    return mac + ciphertext
  }

  // MARK: - Tests

  @Test
  func `Decrypt success`() {
    let message = "Alice: Hello mesh!"
    let timestamp: UInt32 = 1_703_123_456
    let txtType: UInt8 = 0 // Normal text

    guard let payload = createEncryptedPayload(
      timestamp: timestamp,
      txtType: txtType,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

    switch result {
    case let .success(ts, tt, text):
      #expect(ts == timestamp)
      #expect(tt == txtType)
      #expect(text == message)
    case .hmacFailed:
      Issue.record("HMAC verification failed")
    case .decryptFailed:
      Issue.record("Decryption failed")
    case .payloadTooShort:
      Issue.record("Payload too short")
    }
  }

  @Test
  func `Decrypt wrong key`() {
    let message = "Bob: Secret message"
    let timestamp: UInt32 = 1_703_123_456

    guard let payload = createEncryptedPayload(
      timestamp: timestamp,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    // Try to decrypt with wrong key
    let wrongKey = Data([
      0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
      0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF
    ])

    let result = ChannelCrypto.decrypt(payload: payload, secret: wrongKey)

    switch result {
    case .success:
      Issue.record("Should have failed with wrong key")
    case .hmacFailed:
      // Expected - HMAC should fail with wrong key
      break
    case .decryptFailed, .payloadTooShort:
      Issue.record("Wrong failure type - expected hmacFailed")
    }
  }

  @Test
  func `Decrypt corrupted MAC`() {
    let message = "Test message"
    let timestamp: UInt32 = 1_703_123_456

    guard var payload = createEncryptedPayload(
      timestamp: timestamp,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    // Corrupt the MAC (first 2 bytes)
    payload[0] ^= 0xFF
    payload[1] ^= 0xFF

    let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

    switch result {
    case .success:
      Issue.record("Should have failed with corrupted MAC")
    case .hmacFailed:
      // Expected
      break
    case .decryptFailed, .payloadTooShort:
      Issue.record("Wrong failure type - expected hmacFailed")
    }
  }

  @Test
  func `Decrypt payload too short`() {
    // Less than minimum: 2 bytes MAC + 16 bytes (1 AES block)
    let shortPayload = Data([0x00, 0x01, 0x02, 0x03])

    let result = ChannelCrypto.decrypt(payload: shortPayload, secret: testSecret)

    switch result {
    case .payloadTooShort:
      // Expected
      break
    default:
      Issue.record("Expected payloadTooShort")
    }
  }

  @Test
  func `Decrypt empty message`() {
    let message = ""
    let timestamp: UInt32 = 0
    let txtType: UInt8 = 0

    guard let payload = createEncryptedPayload(
      timestamp: timestamp,
      txtType: txtType,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

    switch result {
    case let .success(ts, tt, text):
      #expect(ts == timestamp)
      #expect(tt == txtType)
      #expect(text == message)
    default:
      Issue.record("Expected success for empty message")
    }
  }

  @Test
  func `Decrypt long message`() {
    // Message that spans multiple AES blocks (>11 bytes after header)
    let message = "This is a longer message that will definitely span multiple AES blocks for encryption testing"
    let timestamp: UInt32 = 1_703_123_456
    let txtType: UInt8 = 0

    guard let payload = createEncryptedPayload(
      timestamp: timestamp,
      txtType: txtType,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

    switch result {
    case let .success(ts, tt, text):
      #expect(ts == timestamp)
      #expect(tt == txtType)
      #expect(text == message)
    default:
      Issue.record("Expected success for long message")
    }
  }

  @Test
  func `Decrypt unicode message`() {
    let message = "Hello! 你好! 🌍"
    let timestamp: UInt32 = 1_703_123_456
    let txtType: UInt8 = 0

    guard let payload = createEncryptedPayload(
      timestamp: timestamp,
      txtType: txtType,
      message: message,
      secret: testSecret
    ) else {
      Issue.record("Failed to create test payload")
      return
    }

    let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

    switch result {
    case let .success(ts, tt, text):
      #expect(ts == timestamp)
      #expect(tt == txtType)
      #expect(text == message)
    default:
      Issue.record("Expected success for unicode message")
    }
  }

  @Test
  func constants() {
    #expect(ChannelCrypto.macSize == 2)
    #expect(ChannelCrypto.keySize == 16)
    #expect(ChannelCrypto.timestampSize == 4)
    #expect(ChannelCrypto.txtTypeSize == 1)
    #expect(ChannelCrypto.plaintextHeaderSize == 5)
  }

  @Test
  func `Decrypt with different txtTypes`() {
    let message = "Test message"
    let timestamp: UInt32 = 1_703_123_456

    // Test all valid txt_type values
    for txtType: UInt8 in [0, 1, 2] {
      guard let payload = createEncryptedPayload(
        timestamp: timestamp,
        txtType: txtType,
        message: message,
        secret: testSecret
      ) else {
        Issue.record("Failed to create test payload for txtType \(txtType)")
        continue
      }

      let result = ChannelCrypto.decrypt(payload: payload, secret: testSecret)

      switch result {
      case let .success(ts, tt, text):
        #expect(ts == timestamp)
        #expect(tt == txtType, "txtType mismatch for value \(txtType)")
        #expect(text == message)
      default:
        Issue.record("Expected success for txtType \(txtType)")
      }
    }
  }

  @Test
  func `Decrypt with 32-byte secret uses first 16 bytes for AES`() {
    let message = "Carol: 256-bit key channel"
    let timestamp: UInt32 = 1_703_123_456
    let txtType: UInt8 = 0

    // 32-byte secret whose first 16 bytes match the canonical 16-byte testSecret.
    // Firmware keys AES-128 with the first 16 bytes and HMAC-SHA256 with all 32.
    let secret32 = testSecret + Data([
      0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80,
      0x90, 0xA0, 0xB0, 0xC0, 0xD0, 0xE0, 0xF0, 0x00
    ])

    // Build plaintext: [timestamp: 4B] [txt_type: 1B] [message bytes]
    var plaintext = Data()
    var ts = timestamp.littleEndian
    plaintext.append(Data(bytes: &ts, count: 4))
    plaintext.append(txtType)
    plaintext.append(Data(message.utf8))

    // Encrypt with the 16-byte AES key (the first 16 bytes of the secret).
    guard let ciphertext = encryptAES128ECB(plaintext: plaintext, key: testSecret) else {
      Issue.record("Failed to encrypt test payload")
      return
    }

    // MAC over ciphertext, keyed with the full 32-byte secret.
    let mac = computeMAC(data: ciphertext, key: secret32)
    let payload = mac + ciphertext

    let result = ChannelCrypto.decrypt(payload: payload, secret: secret32)

    switch result {
    case let .success(resultTs, resultType, text):
      #expect(resultTs == timestamp)
      #expect(resultType == txtType)
      #expect(text == message)
    default:
      Issue.record("Expected success for 32-byte secret")
    }
  }

  @Test
  func `group datagram plaintext returns the data type and data field`() {
    let blob = Data([0x13, 0x01, 0xAA, 0x02])
    guard let payload = createEncryptedDatagram(dataType: 0x0120, data: blob, secret: testSecret) else {
      Issue.record("Failed to create datagram payload")
      return
    }

    guard case let .success(plaintext) = ChannelCrypto.decryptPlaintext(payload: payload, secret: testSecret) else {
      Issue.record("Expected plaintext")
      return
    }
    let datagram = ChannelCrypto.readGroupDatagram(plaintext)
    #expect(datagram?.dataType == 0x0120)
    #expect(datagram?.data == blob)
  }

  @Test
  func `group datagram reader rejects a short plaintext`() {
    #expect(ChannelCrypto.readGroupDatagram(Data([0x20, 0x01])) == nil)
  }

  @Test
  func `group datagram reader rejects a length past the plaintext`() {
    var plaintext = Data(count: 16)
    plaintext[0] = 0x20
    plaintext[1] = 0x01
    plaintext[2] = 14
    #expect(ChannelCrypto.readGroupDatagram(plaintext) == nil)
  }

  @Test
  func `channelHash matches SHA256 first byte for 16-byte, zero-padded 32-byte, and full 32-byte keys`() {
    let expected16 = Data(SHA256.hash(data: testSecret))[0]
    #expect(ChannelCrypto.channelHash(for: testSecret) == expected16)

    let zeroPadded32 = testSecret + Data(repeating: 0, count: 16)
    #expect(ChannelCrypto.channelHash(for: zeroPadded32) == expected16)

    let full32 = testSecret + Data(repeating: 0xAB, count: 16)
    let expected32 = Data(SHA256.hash(data: full32))[0]
    #expect(ChannelCrypto.channelHash(for: full32) == expected32)
  }

  private func createEncryptedDatagram(dataType: UInt16, data: Data, secret: Data) -> Data? {
    var plaintext = Data()
    var type = dataType.littleEndian
    plaintext.append(Data(bytes: &type, count: 2))
    plaintext.append(UInt8(data.count))
    plaintext.append(data)
    return createEncryptedRawPlaintext(plaintext, secret: secret)
  }

  private func createEncryptedRawPlaintext(_ plaintext: Data, secret: Data) -> Data? {
    guard let ciphertext = encryptAES128ECB(plaintext: plaintext, key: secret) else { return nil }
    return computeMAC(data: ciphertext, key: secret) + ciphertext
  }
}
