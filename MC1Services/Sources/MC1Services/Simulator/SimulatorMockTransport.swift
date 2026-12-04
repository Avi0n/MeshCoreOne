import Foundation
import MeshCore

/// Mock transport for simulator connections and unit tests.
/// Defaults to a no-op stub; pass `respondsToCommands: true` for interactive simulator loopback.
actor SimulatorMockTransport: MeshTransport {
  private static let simulatorAdvertisementType: UInt8 = 1
  private static let coordinateScale: Double = 1_000_000
  private static let telemetryModeMask: UInt8 = 0b11
  private static let telemetryEnvironmentShift: UInt8 = 4
  private static let telemetryLocationShift: UInt8 = 2
  private static let sendMessageHeaderLength = 13
  private static let sendMessageTextTypeOffset = 1
  private static let sendMessageAttemptOffset = 2
  private static let sendMessageTimestampOffset = 3
  private static let uint32ByteCount = 4
  private static let byteBitShiftMultiplier = 8
  private static let directRouteFlag: UInt8 = 0x01
  private static let simulatedAckTimeoutMilliseconds: UInt32 = 4000
  private static let simulatedRoundTripMilliseconds: UInt32 = 120
  private static let simulatedBatteryMillivolts: UInt16 = 4100
  private static let fallbackAckByteCount = 4

  private let respondsToCommands: Bool
  private let device: DeviceDTO
  private let continuation: AsyncStream<Data>.Continuation
  private var _isConnected = false

  let receivedData: AsyncStream<Data>

  var isConnected: Bool {
    _isConnected
  }

  init(respondsToCommands: Bool = false, device: DeviceDTO = MockDataProvider.simulatorDevice) {
    self.respondsToCommands = respondsToCommands
    self.device = device
    var cont: AsyncStream<Data>.Continuation!
    receivedData = AsyncStream { continuation in
      cont = continuation
    }
    continuation = cont
  }

  func connect() async throws {
    _isConnected = true
  }

  func disconnect() async {
    continuation.finish()
    _isConnected = false
  }

  func send(_ data: Data) async throws {
    guard _isConnected else {
      throw MeshTransportError.notConnected
    }
    if respondsToCommands {
      respond(to: data)
    }
  }

  private func respond(to data: Data) {
    guard let rawCode = data.first, let command = CommandCode(rawValue: rawCode) else { return }
    switch command {
    case .appStart:
      continuation.yield(buildSelfInfoFrame())
    case .getMessage:
      continuation.yield(Data([ResponseCode.noMoreMessages.rawValue]))
    case .getBattery:
      var frame = Data([ResponseCode.battery.rawValue])
      appendLittleEndian(Self.simulatedBatteryMillivolts, to: &frame)
      continuation.yield(frame)
    case .setFloodScope, .sendChannelMessage, .sendChannelData, .resetPath:
      continuation.yield(Data([ResponseCode.ok.rawValue]))
    case .sendMessage:
      respondToSendMessage(data)
    default:
      break
    }
  }

  private func respondToSendMessage(_ data: Data) {
    guard data.count >= Self.sendMessageHeaderLength else { return }
    let textType = data[Self.sendMessageTextTypeOffset]
    let attempt = data[Self.sendMessageAttemptOffset]
    let timestamp = readUInt32LE(from: data, at: Self.sendMessageTimestampOffset)
    let text = String(decoding: data[Self.sendMessageHeaderLength...], as: UTF8.self)
    let expectedAck: Data = if attempt < AckCodeBuilder.attemptCount {
      AckCodeBuilder.expectedAck(
        timestamp: timestamp,
        attempt: attempt,
        text: text,
        senderPublicKey: device.publicKey
      )
    } else {
      Data(repeating: 0, count: Self.fallbackAckByteCount)
    }

    var sentFrame = Data([ResponseCode.messageSent.rawValue, Self.directRouteFlag])
    sentFrame.append(expectedAck)
    appendLittleEndian(Self.simulatedAckTimeoutMilliseconds, to: &sentFrame)
    continuation.yield(sentFrame)

    if textType == MeshCore.TextType.plainText.rawValue {
      var ackFrame = Data([ResponseCode.ack.rawValue])
      ackFrame.append(expectedAck)
      appendLittleEndian(Self.simulatedRoundTripMilliseconds, to: &ackFrame)
      continuation.yield(ackFrame)
    }
  }

  private func buildSelfInfoFrame() -> Data {
    var frame = Data([
      ResponseCode.selfInfo.rawValue,
      Self.simulatorAdvertisementType,
      UInt8(bitPattern: Int8(clamping: device.txPower)),
      UInt8(bitPattern: Int8(clamping: device.maxTxPower))
    ])
    frame.append(device.publicKey)
    appendLittleEndian(Int32((device.latitude * Self.coordinateScale).rounded()), to: &frame)
    appendLittleEndian(Int32((device.longitude * Self.coordinateScale).rounded()), to: &frame)
    let telemetryByte = ((device.telemetryModeEnv & Self.telemetryModeMask) << Self.telemetryEnvironmentShift)
      | ((device.telemetryModeLoc & Self.telemetryModeMask) << Self.telemetryLocationShift)
      | (device.telemetryModeBase & Self.telemetryModeMask)
    frame.append(contentsOf: [
      device.multiAcks,
      device.advertLocationPolicy,
      telemetryByte,
      device.manualAddContacts ? 1 : 0
    ])
    appendLittleEndian(device.frequency, to: &frame)
    appendLittleEndian(device.bandwidth, to: &frame)
    frame.append(contentsOf: [device.spreadingFactor, device.codingRate])
    frame.append(contentsOf: device.nodeName.utf8)
    return frame
  }

  private func appendLittleEndian(_ value: some FixedWidthInteger, to data: inout Data) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  private func readUInt32LE(from data: Data, at offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for byteIndex in 0..<Self.uint32ByteCount {
      value |= UInt32(data[offset + byteIndex]) << (byteIndex * Self.byteBitShiftMultiplier)
    }
    return value
  }
}
