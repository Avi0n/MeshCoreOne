import AVFoundation
import CoreLocation
import OSLog

private let logger = Logger(subsystem: "com.mc1", category: "LiveMapSound")

/// Plays Live Map sounds from preloaded buffers, only while the workspace is active and the app is in
/// the foreground. Off by default and not persisted; `.playback` mixes with others and plays in Silent mode.
@Observable
@MainActor
final class LiveMapSoundEngine {
  static let playerCount = 8
  /// Stereo placement width; 1 pans a sound fully left or right.
  static let panWidth: Float = 0.8

  var isEnabled = false {
    didSet { updateRunning() }
  }

  private(set) var isActive = true

  @ObservationIgnored private let engine = AVAudioEngine()
  /// Sounds that start together add up, so a burst of them would clip without it.
  @ObservationIgnored private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
    componentType: kAudioUnitType_Effect,
    componentSubType: kAudioUnitSubType_PeakLimiter,
    componentManufacturer: kAudioUnitManufacturer_Apple,
    componentFlags: 0,
    componentFlagsMask: 0
  ))
  @ObservationIgnored private var players: [AVAudioPlayerNode] = []
  @ObservationIgnored private var buffers: [LiveMapSound: AVAudioPCMBuffer] = [:]
  @ObservationIgnored private var nextPlayer = 0
  @ObservationIgnored private var policy = LiveMapSoundPolicy()
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var isPrepared = false

  private var shouldRun: Bool {
    isEnabled && isActive
  }

  /// Foreground and workspace activity. Inactive silences and stops the engine.
  func setActive(_ active: Bool) {
    guard active != isActive else { return }
    isActive = active
    updateRunning()
  }

  func play(
    _ crossings: [LiveMapAnimationScheduler.Crossing],
    packetsInFlight: Int,
    radioLocation: CLLocationCoordinate2D?,
    mapHeading: CLLocationDirection
  ) {
    guard shouldRun, engine.isRunning else { return }
    for crossing in policy.select(crossings, packetsInFlight: packetsInFlight, at: Date()) {
      let sound = LiveMapSound(crossing: crossing)
      guard let buffer = buffers[sound], !players.isEmpty else { continue }
      let player = players[nextPlayer]
      nextPlayer = (nextPlayer + 1) % players.count
      player.pan = Self.pan(for: crossing.coordinate, from: radioLocation, mapHeading: mapHeading)
      player.stop()
      player.scheduleBuffer(buffer, at: nil, options: .interrupts)
      player.play()
    }
  }

  /// Placement by bearing from this radio, relative to the map heading.
  static func pan(
    for coordinate: CLLocationCoordinate2D,
    from origin: CLLocationCoordinate2D?,
    mapHeading: CLLocationDirection
  ) -> Float {
    guard let origin else { return 0 }
    let lat1 = origin.latitude * .pi / 180
    let lat2 = coordinate.latitude * .pi / 180
    let deltaLon = (coordinate.longitude - origin.longitude) * .pi / 180
    let y = sin(deltaLon) * cos(lat2)
    let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(deltaLon)
    guard x != 0 || y != 0 else { return 0 }
    let bearing = atan2(y, x) - mapHeading * .pi / 180
    return Float(sin(bearing)) * panWidth
  }

  // MARK: - Engine

  private func updateRunning() {
    if shouldRun {
      start()
    } else {
      stop()
    }
  }

  private func prepare() {
    guard !isPrepared else { return }
    isPrepared = true
    for sound in LiveMapSound.allCases {
      guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: LiveMapSound.fileExtension) else {
        logger.error("Missing Live Map sound \(sound.rawValue, privacy: .public)")
        continue
      }
      do {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat,
          frameCapacity: AVAudioFrameCount(file.length)
        ) else { continue }
        try file.read(into: buffer)
        buffers[sound] = buffer
      } catch {
        logger.error("Failed to load Live Map sound: \(error.localizedDescription)")
      }
    }
    let format = buffers.values.first?.format
    for _ in 0..<Self.playerCount {
      let player = AVAudioPlayerNode()
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: format)
      players.append(player)
    }
    engine.attach(limiter)
    engine.connect(engine.mainMixerNode, to: limiter, format: nil)
    engine.connect(limiter, to: engine.outputNode, format: nil)
    observeSession()
  }

  private func start() {
    prepare()
    guard !engine.isRunning else { return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, options: [.mixWithOthers])
      try session.setActive(true)
      try engine.start()
    } catch {
      logger.error("Live Map sound engine failed to start: \(error.localizedDescription)")
    }
  }

  private func stop() {
    players.forEach { $0.stop() }
    guard engine.isRunning else { return }
    engine.stop()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  /// An interruption or route change stops the engine; restart it once it ends.
  private func observeSession() {
    let center = NotificationCenter.default
    let restart: @Sendable (Notification) -> Void = { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.shouldRun else { return }
        self.start()
      }
    }
    observers = [
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
        let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
          .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        MainActor.assumeIsolated {
          if type == .began {
            self?.players.forEach { $0.stop() }
          } else if let self, self.shouldRun {
            self.start()
          }
        }
      },
      center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main, using: restart),
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main, using: restart),
    ]
  }

  isolated deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
  }
}
