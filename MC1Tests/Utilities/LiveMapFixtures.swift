import CoreLocation
import CryptoKit
import Foundation
@testable import MC1
@testable import MC1Services
@testable import MeshCore

/// Live Map test fixtures built from the real `RxLogEntryDTO` and DTO initializers.
enum LiveMapFixtures {
  static let traceHeaderSize = 9

  static func coordinate(_ latitude: Double, _ longitude: Double = -120.0) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  static func floodEntry(
    payloadType: PayloadType = .groupText,
    path: [UInt8],
    payload: Data = Data([0x00, 0x00]),
    receivedAt: Date = Date()
  ) -> RxLogEntryDTO {
    entry(routeType: .flood, payloadType: payloadType, path: path, payload: payload, receivedAt: receivedAt)
  }

  static func entry(
    routeType: RouteType,
    payloadType: PayloadType,
    path: [UInt8],
    payload: Data,
    receivedAt: Date = Date(),
    channelName: String? = nil,
    decodedText: String? = nil
  ) -> RxLogEntryDTO {
    let parsed = ParsedRxLogData(
      snr: nil,
      rssi: nil,
      rawPayload: payload,
      routeType: routeType,
      payloadType: payloadType,
      payloadVersion: 0,
      payloadTypeBits: payloadType.rawValue & 0x0F,
      transportCode: nil,
      pathLength: UInt8(path.count),
      pathNodes: path,
      packetPayload: payload
    )
    return RxLogEntryDTO(
      radioID: UUID(),
      receivedAt: receivedAt,
      from: parsed,
      channelName: channelName,
      decodedText: decodedText
    )
  }

  static func signedAdvert(_ key: Curve25519.Signing.PrivateKey) -> Data {
    let publicKey = key.publicKey.rawRepresentation
    let timestamp = Data([0x01, 0x02, 0x03, 0x04])
    let appData = Data([0x81, 0x41, 0x42])
    let signature = (try? key.signature(for: publicKey + timestamp + appData)) ?? Data()
    return publicKey + timestamp + signature + appData
  }

  static func contact(
    _ first: UInt8,
    _ second: UInt8,
    _ name: String,
    type: ContactType = .repeater,
    latitude: Double,
    longitude: Double = -120.0,
    advertTimestamp: UInt32 = 0
  ) -> ContactDTO {
    contact(
      publicKey: Data([first, second] + Array(repeating: UInt8(0), count: 30)),
      name,
      type: type,
      latitude: latitude,
      longitude: longitude,
      advertTimestamp: advertTimestamp
    )
  }

  static func contact(
    publicKey: Data,
    _ name: String,
    type: ContactType = .repeater,
    latitude: Double,
    longitude: Double = -120.0,
    advertTimestamp: UInt32 = 0
  ) -> ContactDTO {
    ContactDTO(
      id: UUID(),
      radioID: UUID(),
      publicKey: publicKey,
      name: name,
      typeRawValue: type.rawValue,
      flags: 0,
      outPathLength: 0,
      outPath: Data(),
      lastAdvertTimestamp: advertTimestamp,
      latitude: latitude,
      longitude: longitude,
      lastModified: 0,
      lastHeardTimestamp: nil,
      nickname: nil,
      isBlocked: false,
      isMuted: false,
      isFavorite: false,
      lastMessageDate: nil,
      unreadCount: 0
    )
  }

  static func discovered(_ first: UInt8, _ second: UInt8, _ name: String, latitude: Double, longitude: Double) -> DiscoveredNodeDTO {
    DiscoveredNodeDTO(
      id: UUID(),
      radioID: UUID(),
      publicKey: Data([first, second] + Array(repeating: UInt8(0), count: 30)),
      name: name,
      typeRawValue: ContactType.repeater.rawValue,
      lastHeard: Date(),
      lastAdvertTimestamp: 0,
      latitude: latitude,
      longitude: longitude,
      outPathLength: 0,
      outPath: Data(),
      inboundHopCount: nil,
      inboundHopAdvertTimestamp: nil
    )
  }
}
