import Foundation
import MC1Services

/// The Live Map sound family. Each event always plays the same file, so people learn what it means.
enum LiveMapSound: String, CaseIterable {
  case hop = "live-map-hop"
  case hopUncertain = "live-map-hop-uncertain"
  case arrivalAdvert = "live-map-arrival-advert"
  case arrivalGroupText = "live-map-arrival-group-text"
  case arrivalDirectMessage = "live-map-arrival-direct-message"
  case arrivalTrace = "live-map-arrival-trace"
  case arrivalAck = "live-map-arrival-ack"
  case arrivalRequest = "live-map-arrival-request"
  case arrivalResponse = "live-map-arrival-response"
  case arrivalGroupData = "live-map-arrival-group-data"
  case arrivalAnonRequest = "live-map-arrival-anon-request"
  case arrivalPath = "live-map-arrival-path"
  case arrivalMultipart = "live-map-arrival-multipart"
  case arrivalControl = "live-map-arrival-control"
  case arrivalRawCustom = "live-map-arrival-raw-custom"
  case arrivalUnknown = "live-map-arrival-unknown"

  static let fileExtension = "caf"

  var isArrival: Bool {
    self != .hop && self != .hopUncertain
  }

  init(crossing: LiveMapAnimationScheduler.Crossing) {
    switch crossing.kind {
    case let .hop(_, confidence):
      self = confidence == .fallback || confidence == .implausible ? .hopUncertain : .hop
    case .arrival:
      self = switch LiveMapPacketStyle(crossing.payloadType) {
      case .advert: .arrivalAdvert
      case .groupText: .arrivalGroupText
      case .directMessage: .arrivalDirectMessage
      case .trace: .arrivalTrace
      case .ack: .arrivalAck
      case .request: .arrivalRequest
      case .response: .arrivalResponse
      case .groupData: .arrivalGroupData
      case .anonRequest: .arrivalAnonRequest
      case .path: .arrivalPath
      case .multipart: .arrivalMultipart
      case .control: .arrivalControl
      case .rawCustom: .arrivalRawCustom
      case .unknown: .arrivalUnknown
      }
    }
  }
}
