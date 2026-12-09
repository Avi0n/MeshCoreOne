import Foundation

extension MessageService {
  enum ChannelTransmission {
    case text(String)
    case datagram(dataType: UInt16, payload: Data)
  }

  /// `im4:` and supported `sq1:` go out as group data with the stored sender name,
  /// so a later rename does not change the payload.
  func channelTransmission(
    text: String,
    senderNodeName: String?,
    radioID: UUID,
    meshSeqSendTime: UInt32? = nil
  ) async throws -> ChannelTransmission {
    if MCOImageCodec.isChannelDataText(text) {
      return try .datagram(
        dataType: MCOImageTransport.applicationDataType,
        payload: channelMCOImagePayload(text, senderName: senderNodeName ?? "")
      )
    }
    if let senderNodeName,
       let rawPayload = try? MeshSeqCodec.rawPayload(fromText: text) {
      return try .datagram(
        dataType: MeshSeqTransport.applicationDataType,
        payload: channelMeshSeqPayload(
          rawPayload: rawPayload,
          senderName: senderNodeName,
          sendTime: meshSeqSendTime ?? 0
        )
      )
    }
    try await rejectIfChannelTextTooLong(text, radioID: radioID)
    return .text(text)
  }

  /// Canonical channel MCOimg text for this radio: `im4:` when it can send group data,
  /// otherwise the `im3:` text as group text. `im4:` has no `im3:` form, so older radios reject it.
  func canonicalChannelMCOImageText(_ text: String, senderName: String, device: DeviceDTO) async throws -> String {
    if device.supportsChannelData {
      let canonical = try MCOImageCodec.text(fromAppPayload: MCOImageCodec.channelAppPayload(fromText: text))
      _ = try channelMCOImagePayload(canonical, senderName: senderName)
      return canonical
    }
    guard !MCOImageCodec.isChannelDataText(text) else {
      throw MessageServiceError.channelDataUnsupported
    }
    guard case .raster = MCOImageCodec.content(from: text) else { throw MCOImageCodecError.damaged }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    try await rejectIfChannelTextTooLong(trimmed, radioID: device.radioID)
    return trimmed
  }

  func canonicalChannelMeshSeqText(
    _ text: String,
    senderName: String,
    device: DeviceDTO
  ) async throws -> (text: String, senderNodeName: String?) {
    let canonical = try MeshSeqCodec.canonicalText(from: text)
    let rawPayload = try MeshSeqCodec.rawPayload(fromText: canonical)
    return try await canonicalChannelMeshSeqText(
      canonical: canonical,
      rawPayload: rawPayload,
      senderName: senderName,
      device: device
    )
  }

  func canonicalChannelMeshSeqText(
    canonical: String,
    rawPayload: Data,
    senderName: String,
    device: DeviceDTO
  ) async throws -> (text: String, senderNodeName: String?) {
    let cleanedName = MeshSeqTextCleaner.cleanName(senderName)
    if device.supportsChannelData {
      _ = try channelMeshSeqPayload(rawPayload: rawPayload, senderName: cleanedName, sendTime: 0)
      return (canonical, cleanedName)
    }
    let maxBytes = ProtocolLimits.maxChannelMessageLength(nodeNameByteCount: device.nodeName.utf8.count)
    guard canonical.utf8.count <= maxBytes else {
      throw MessageServiceError.channelDataUnsupported
    }
    return (canonical, nil)
  }
}

public extension MessageService {
  /// Refreshes a user-initiated MCOimg resend before its queue envelope captures the wire text.
  func prepareMCOImageForResend(_ message: MessageDTO) async throws -> MessageDTO {
    guard message.mcoImage != nil else { return message }
    var refreshed = message
    if message.channelIndex != nil {
      guard let device = try await dataStore.fetchDevice(radioID: message.radioID) else {
        throw MessageServiceError.notConnected
      }
      // The nonce byte keeps its size, so the canonical text's budget check still holds.
      refreshed.text = try await MCOImageCodec.refreshNonce(in: canonicalChannelMCOImageText(
        message.text, senderName: message.senderNodeName ?? "", device: device
      ))
    } else {
      refreshed.text = try MCOImageCodec.refreshNonce(in: message.text)
      guard refreshed.text.utf8.count <= ProtocolLimits.maxDirectMessageLength else {
        throw MessageServiceError.messageTooLong
      }
    }
    try await dataStore.updateMessageText(id: message.id, text: refreshed.text)
    return refreshed
  }

  internal func prepareChannelMessage(
    _ text: String,
    radioID: UUID
  ) async throws -> (text: String, senderNodeName: String?) {
    if MCOImageCodec.isMCOImageText(text) {
      guard let device = try await dataStore.fetchDevice(radioID: radioID) else {
        throw MessageServiceError.notConnected
      }
      return try await (canonicalChannelMCOImageText(text, senderName: device.nodeName, device: device), device.nodeName)
    }
    if case let .decoded(canonical, rawPayload, _) = MeshSeqCodec.parsePasted(text) {
      guard let device = try await dataStore.fetchDevice(radioID: radioID) else {
        throw MessageServiceError.notConnected
      }
      return try await canonicalChannelMeshSeqText(
        canonical: canonical,
        rawPayload: rawPayload,
        senderName: device.nodeName,
        device: device
      )
    }
    try await rejectIfChannelTextTooLong(text, radioID: radioID)
    return (text, nil)
  }

  internal func channelMCOImagePayload(_ text: String, senderName: String) throws -> Data {
    let payload = try MCOImageTransport.encode(text: text, senderName: senderName)
    guard payload.count <= ChannelAppDataEnvelope.maximumChannelDataBytes else {
      throw MessageServiceError.messageTooLong
    }
    return payload
  }

  internal func channelMeshSeqPayload(rawPayload: Data, senderName: String, sendTime: UInt32) throws -> Data {
    let payload = try MeshSeqTransport.encode(rawPayload: rawPayload, senderName: senderName, sendTime: sendTime)
    guard payload.count <= ChannelAppDataEnvelope.maximumChannelDataBytes else {
      throw MessageServiceError.messageTooLong
    }
    return payload
  }

  internal func channelMeshSeqPayload(_ text: String, senderName: String, sendTime: UInt32) throws -> Data {
    let payload = try MeshSeqTransport.encode(text: text, senderName: senderName, sendTime: sendTime)
    guard payload.count <= ChannelAppDataEnvelope.maximumChannelDataBytes else {
      throw MessageServiceError.messageTooLong
    }
    return payload
  }
}
