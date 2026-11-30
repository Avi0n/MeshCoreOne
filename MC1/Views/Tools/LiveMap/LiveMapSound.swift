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
  case arrivalOther = "live-map-arrival-other"

  static let fileExtension = "caf"
  /// −20 dB: about a quarter as loud. ACKs and adverts are frequent background traffic.
  static let backgroundGain: Float = 0.1

  /// Player volume for this sound.
  var gain: Float {
    self == .arrivalAck || self == .arrivalAdvert ? Self.backgroundGain : 1
  }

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
      case .other: .arrivalOther
      }
    }
  }
}
