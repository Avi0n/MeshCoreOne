import Foundation

public struct MeshSeqNote: Sendable, Equatable, Hashable {
  public let startStep: Int
  public let lengthSteps: Int
  public let pitch: Int

  public init(startStep: Int, lengthSteps: Int, pitch: Int) {
    self.startStep = startStep
    self.lengthSteps = lengthSteps
    self.pitch = pitch
  }
}

public struct MeshSeqHeldSegment: Sendable, Equatable, Hashable {
  public let startStep: Int
  public let lengthSteps: Int
  public let pitches: [Int]

  public init(startStep: Int, lengthSteps: Int, pitches: [Int]) {
    self.startStep = startStep
    self.lengthSteps = lengthSteps
    self.pitches = pitches
  }
}

public struct MeshSeqVoice: Sendable, Equatable, Hashable {
  public var lowestNote: Int
  public var instrument: Int
  public var notes: [MeshSeqNote]
  public var endStep: Int
  public var level: Int?
  public var glide: Bool
  public var fastArpMs: Int?

  public init(
    lowestNote: Int,
    instrument: Int,
    notes: [MeshSeqNote] = [],
    endStep: Int = 0,
    level: Int? = nil,
    glide: Bool = false,
    fastArpMs: Int? = nil
  ) {
    self.lowestNote = lowestNote
    self.instrument = instrument
    self.notes = notes
    self.endStep = endStep
    self.level = level
    self.glide = glide
    self.fastArpMs = fastArpMs
  }

  public var totalSteps: Int {
    let lastNoteEnd = notes.reduce(0) { max($0, $1.startStep + $1.lengthSteps) }
    return max(lastNoteEnd, endStep)
  }
}

public struct MeshSeqDrumHit: Sendable, Equatable, Hashable {
  public let step: Int
  public let sound: Int
  public let isSoft: Bool

  public init(step: Int, sound: Int, isSoft: Bool) {
    self.step = step
    self.sound = sound
    self.isSoft = isSoft
  }
}

public struct MeshSeqDrumPattern: Sendable, Equatable, Hashable {
  public static let soundCount = 8

  /// Sorted step indices (`0..<patternSteps`) for each of the 8 kit sounds.
  public var hitsBySound: [[Int]]

  public init(hitsBySound: [[Int]] = Array(repeating: [], count: soundCount)) {
    self.hitsBySound = hitsBySound
  }

  public func hasHits(within patternSteps: Int) -> Bool {
    hitsBySound.contains { steps in steps.contains { $0 < patternSteps } }
  }
}

public struct MeshSeqDrums: Sendable, Equatable, Hashable {
  public var bars: Int
  public var patterns: [MeshSeqDrumPattern]
  public var softPatterns: [MeshSeqDrumPattern]
  public var order: [Int]
  public var level: Int?

  public init(
    bars: Int = 2,
    patterns: [MeshSeqDrumPattern] = [MeshSeqDrumPattern()],
    softPatterns: [MeshSeqDrumPattern] = [MeshSeqDrumPattern()],
    order: [Int] = [],
    level: Int? = nil
  ) {
    self.bars = bars
    self.patterns = patterns
    self.softPatterns = softPatterns
    self.order = order
    self.level = level
  }
}

public struct MeshSeqSong: Sendable, Equatable {
  public static let fullLevel = 15
  public static let maxVoices = 10
  public static let maxPatterns = 8
  public static let maxSwing = 100
  public static let defaultFastArpMs = 20
  public static let minimumFastArpMs = 10
  public static let maxSequenceSeconds: Double = 600
  public static let minLoopSeconds: Double = 1
  public static let softHitGain: Double = 0.31622776601683794 // 10^(-10/20)
  public static let standardBeatsPerBar = 4
  public static let secondsPerMinute = 60.0
  private static let tripletDivisor = 3
  private static let eighthSwingSubdivision = 2
  private static let sixteenthSwingSubdivision = 4
  private static let swingDivisor = 300.0
  private static let meterDenominators = [4, 8, 16, 32]
  private static let levelStepDB = 2.0
  private static let decibelDivisor = 20.0

  public var stepsPerQuarter: Int
  public var bpm: Int
  public var customBarSteps: Int?
  public var hasLoopFlag: Bool
  public var pickupSteps: Int?
  public var swingAmount: Int
  public var swingSixteenths: Bool
  public var message: String?
  public var voices: [MeshSeqVoice]
  public var voiceGroups: [[Int]]
  public var drums: MeshSeqDrums

  public init(
    stepsPerQuarter: Int,
    bpm: Int,
    customBarSteps: Int? = nil,
    hasLoopFlag: Bool = false,
    pickupSteps: Int? = nil,
    swingAmount: Int = 0,
    swingSixteenths: Bool = false,
    message: String? = nil,
    voices: [MeshSeqVoice] = [],
    voiceGroups: [[Int]] = [],
    drums: MeshSeqDrums = MeshSeqDrums()
  ) {
    self.stepsPerQuarter = stepsPerQuarter
    self.bpm = bpm
    self.customBarSteps = customBarSteps
    self.hasLoopFlag = hasLoopFlag
    self.pickupSteps = pickupSteps
    self.swingAmount = swingAmount
    self.swingSixteenths = swingSixteenths
    self.message = message
    self.voices = voices
    self.voiceGroups = voiceGroups
    self.drums = drums
  }

  public var loopsByDefault: Bool {
    hasLoopFlag && durationSeconds >= Self.minLoopSeconds
  }

  public var barSteps: Int {
    if let customBarSteps, customBarSteps > 0 {
      return customBarSteps
    }
    return Self.standardBeatsPerBar * stepsPerQuarter
  }

  public var patternSteps: Int {
    drums.bars * barSteps
  }

  public var leadSteps: Int {
    guard let pickupSteps, pickupSteps > 0, pickupSteps < barSteps else { return 0 }
    return barSteps - pickupSteps
  }

  public var effectiveDrumOrder: [Int]? {
    let rawOrder = drums.order.isEmpty ? [0] : drums.order
    let clampedOrder = rawOrder.map { ($0 >= 0 && $0 < drums.patterns.count) ? $0 : 0 }
    let hasAnyHit = Set(clampedOrder).contains { drums.patterns[$0].hasHits(within: patternSteps) }
    return hasAnyHit ? clampedOrder : nil
  }

  public var drumTotalSteps: Int {
    guard let order = effectiveDrumOrder else { return 0 }
    return patternSteps * order.count
  }

  public var totalSteps: Int {
    let maxVoice = voices.reduce(0) { max($0, $1.totalSteps) }
    return max(drumTotalSteps, maxVoice)
  }

  public var stepDurationSeconds: Double {
    guard bpm > 0, stepsPerQuarter > 0 else { return 0 }
    return Self.secondsPerMinute / Double(bpm) / Double(stepsPerQuarter)
  }

  public var durationSeconds: Double {
    let steps = totalSteps
    guard steps > 0 else { return 0 }
    return Double(steps) * stepDurationSeconds
  }

  public var isPlayable: Bool {
    totalSteps > 0 && durationSeconds > 0
  }

  public var meterDisplayString: String {
    let denomBase = Self.standardBeatsPerBar * stepsPerQuarter
    let steps = barSteps
    for denominator in Self.meterDenominators {
      let scaled = steps * denominator
      if denomBase > 0, scaled % denomBase == 0 {
        return "\(scaled / denomBase)/\(denominator)"
      }
    }
    return "\(steps)st"
  }

  public var swingUnit: Int {
    guard swingAmount > 0, stepsPerQuarter % Self.tripletDivisor != 0 else { return 0 }
    let divisor = swingSixteenths ? Self.sixteenthSwingSubdivision : Self.eighthSwingSubdivision
    guard stepsPerQuarter % divisor == 0 else { return 0 }
    let unit = stepsPerQuarter / divisor
    return unit >= 1 ? unit : 0
  }

  public var swingOffsetSteps: Double {
    let unit = swingUnit
    guard unit > 0 else { return 0 }
    return Double(unit) * Double(min(swingAmount, Self.maxSwing)) / Self.swingDivisor
  }

  public func swungStep(_ step: Int) -> Double {
    let unit = swingUnit
    guard unit > 0 else { return Double(step) }
    let period = 2 * unit
    let offset = swingOffsetSteps
    let posInPeriod = (((step + leadSteps) % period) + period) % period
    let unitDouble = Double(unit)
    let posDouble = Double(posInPeriod)
    let delta: Double = if posInPeriod <= unit {
      posDouble * (unitDouble + offset) / unitDouble
    } else {
      unitDouble + offset + (posDouble - unitDouble) * (unitDouble - offset) / unitDouble
    }
    return Double(step) + delta - posDouble
  }

  public static func levelGain(for level: Int?) -> Double {
    guard let level, level < fullLevel else { return 1.0 }
    let clamped = max(0, level)
    return pow(10.0, -Double(fullLevel - clamped) * levelStepDB / decibelDivisor)
  }

  public static func heldSegments(from notes: [MeshSeqNote]) -> [MeshSeqHeldSegment] {
    var events: [(step: Int, delta: Int, pitch: Int)] = []
    events.reserveCapacity(notes.count * 2)
    for note in notes {
      events.append((step: note.startStep, delta: 1, pitch: note.pitch))
      events.append((step: note.startStep + note.lengthSteps, delta: -1, pitch: note.pitch))
    }
    events.sort { $0.step < $1.step }

    var held: [Int: Int] = [:]
    var boundaries: [(step: Int, pitches: [Int])] = []
    var index = 0
    while index < events.count {
      let step = events[index].step
      var struck = false
      while index < events.count, events[index].step == step {
        let event = events[index]
        held[event.pitch, default: 0] += event.delta
        if event.delta > 0 {
          struck = true
        }
        index += 1
      }
      let pitches = held.compactMap { $0.value > 0 ? $0.key : nil }.sorted()
      if let last = boundaries.last, !struck, last.pitches == pitches {
        continue
      }
      boundaries.append((step: step, pitches: pitches))
    }

    guard boundaries.count >= 2 else { return [] }
    var segments: [MeshSeqHeldSegment] = []
    for i in 0..<(boundaries.count - 1) {
      let current = boundaries[i]
      let next = boundaries[i + 1]
      if !current.pitches.isEmpty, next.step > current.step {
        segments.append(MeshSeqHeldSegment(
          startStep: current.step,
          lengthSteps: next.step - current.step,
          pitches: current.pitches
        ))
      }
    }
    return segments
  }

  public func fastArpGroupMap() -> (leaders: [Int: (stepMs: Int, members: [Int])], suppressedMembers: Set<Int>) {
    var leaders: [Int: (stepMs: Int, members: [Int])] = [:]
    var suppressedMembers = Set<Int>()
    for group in voiceGroups {
      guard let first = group.first,
            first >= 0,
            first < voices.count,
            let stepMs = voices[first].fastArpMs else {
        continue
      }
      leaders[first] = (stepMs: stepMs, members: group)
      for member in group.dropFirst() where member >= 0 && member < voices.count {
        suppressedMembers.insert(member)
      }
    }
    return (leaders: leaders, suppressedMembers: suppressedMembers)
  }

  public func mixFactors() -> (busGain: Double, voiceShare: [Double]) {
    var share = Array(repeating: 1.0, count: voices.count)
    var groupedVoices = Set<Int>()
    var activeParts = 0

    for group in voiceGroups {
      let active = group.filter { $0 >= 0 && $0 < voices.count && !voices[$0].notes.isEmpty }
      guard active.count >= 2 else { continue }
      activeParts += 1
      if let first = group.first, first >= 0, first < voices.count, voices[first].fastArpMs != nil {
        for voiceIndex in active {
          share[voiceIndex] = voiceIndex == first ? 1.0 : 0.0
          groupedVoices.insert(voiceIndex)
        }
        continue
      }
      let groupShare = 1.0 / sqrt(Double(active.count))
      for voiceIndex in active {
        share[voiceIndex] = groupShare
        groupedVoices.insert(voiceIndex)
      }
    }

    for (index, voice) in voices.enumerated() where !groupedVoices.contains(index) && !voice.notes.isEmpty {
      activeParts += 1
    }

    let busGain = activeParts > 2 ? sqrt(2.0 / Double(activeParts)) : 1.0
    return (busGain, share)
  }

  public func glideFromPitches(for voiceIndex: Int) -> [Int?] {
    guard voiceIndex >= 0, voiceIndex < voices.count else { return [] }
    let voice = voices[voiceIndex]
    guard voice.glide else { return Array(repeating: nil, count: voice.notes.count) }
    return voice.notes.enumerated().map { index, note in
      guard index > 0 else { return nil }
      let previous = voice.notes[index - 1]
      if previous.startStep + previous.lengthSteps >= note.startStep, previous.pitch != note.pitch {
        return previous.pitch
      }
      return nil
    }
  }

  /// Streams drum hits intersecting `stepRange` in O(1) extra memory without expanding the full song.
  public func forEachDrumHit(in stepRange: Range<Int>, _ body: (MeshSeqDrumHit) -> Void) {
    let limit = min(stepRange.upperBound, totalSteps)
    let start = max(0, stepRange.lowerBound)
    guard start < limit, let order = effectiveDrumOrder, patternSteps > 0 else { return }

    let firstSlot = start / patternSteps
    let lastSlot = (limit - 1) / patternSteps
    for slot in firstSlot...lastSlot {
      let slotStart = slot * patternSteps
      let patternIndex = order[slot % order.count]
      let pattern = drums.patterns[patternIndex]
      let softPattern = patternIndex < drums.softPatterns.count ? drums.softPatterns[patternIndex] : nil
      for sound in 0..<MeshSeqDrumPattern.soundCount {
        let steps = pattern.hitsBySound[sound]
        guard !steps.isEmpty else { continue }
        let softSteps = softPattern?.hitsBySound[sound] ?? []
        let softSet = softSteps.isEmpty ? Set<Int>() : Set(softSteps)
        for localStep in steps where localStep < patternSteps {
          let globalStep = slotStart + localStep
          if globalStep >= start, globalStep < limit {
            body(MeshSeqDrumHit(step: globalStep, sound: sound, isSoft: softSet.contains(localStep)))
          }
        }
      }
    }
  }

  public func drumEvents(upTo limitSteps: Int? = nil) -> [MeshSeqDrumHit] {
    let targetSteps = min(limitSteps ?? totalSteps, totalSteps)
    var hits: [MeshSeqDrumHit] = []
    forEachDrumHit(in: 0..<targetSteps) { hit in
      hits.append(hit)
    }
    hits.sort { lhs, rhs in
      if lhs.step != rhs.step { return lhs.step < rhs.step }
      return lhs.sound < rhs.sound
    }
    return hits
  }
}
