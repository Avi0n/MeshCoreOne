import AVFoundation
import Foundation

extension MeshSeqPlaybackController {
  func installAudioObservers(on center: NotificationCenter) {
    let interruption = center.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: nil,
      queue: nil
    ) { [weak self] notification in
      let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let isBegan = rawType == AVAudioSession.InterruptionType.began.rawValue
      Task { @MainActor [weak self] in
        if isBegan { self?.stop() }
      }
    }

    let routeChange = center.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: nil,
      queue: nil
    ) { [weak self] notification in
      let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      let isOldUnavailable = rawReason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
      Task { @MainActor [weak self] in
        if isOldUnavailable { self?.stop() }
      }
    }

    let engineConfig = center.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.stop()
      }
    }

    observerTokens = [interruption, routeChange, engineConfig]
  }
}
