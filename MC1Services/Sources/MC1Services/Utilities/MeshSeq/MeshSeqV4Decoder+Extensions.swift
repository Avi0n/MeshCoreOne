import Foundation

extension MeshSeqV4Decoder {
  static func readDrumPattern(
    bytes: [UInt8],
    cursor: inout Int,
    limit: Int,
    patternSteps: Int
  ) throws -> MeshSeqDrumPattern {
    guard cursor < limit else { throw MeshSeqCodecError.damaged }
    let mask = bytes[cursor]
    cursor += 1
    let byteCount = (patternSteps + 7) / 8
    var hitsBySound = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
    for sound in 0..<MeshSeqDrumPattern.soundCount {
      guard (mask & (1 << sound)) != 0 else { continue }
      guard cursor + byteCount <= limit else { throw MeshSeqCodecError.damaged }
      var steps: [Int] = []
      for step in 0..<patternSteps where (bytes[cursor + (step >> 3)] & (1 << (step & 7))) != 0 {
        steps.append(step)
      }
      hitsBySound[sound] = steps
      cursor += byteCount
    }
    return MeshSeqDrumPattern(hitsBySound: hitsBySound)
  }

  private struct PendingExtensions {
    var levels: [Int: Int] = [:]
    var soft: [Int: MeshSeqDrumPattern] = [:]
    var groups: [Int] = []
    var glideMask = 0
    var fastArps: [(voiceIndex: Int, stepMs: Int)] = []
  }

  static func parseExtensions(
    bytes: [UInt8],
    cursor: inout Int,
    song: inout MeshSeqSong,
    patternSteps: Int,
    totalExpandedEvents: inout Int,
    maxTotalExpandedEvents: Int?
  ) throws {
    var pending = PendingExtensions()
    var seenKnownTypes = Set<UInt8>()

    while cursor < bytes.count {
      guard cursor + 2 <= bytes.count else { throw MeshSeqCodecError.damaged }
      let type = bytes[cursor]
      cursor += 1
      if type >= extArrange, type <= extFast {
        guard seenKnownTypes.insert(type).inserted else { throw MeshSeqCodecError.damaged }
      }
      let blockLength = try readVarint(bytes: bytes, cursor: &cursor, limit: bytes.count)
      guard cursor + blockLength <= bytes.count else { throw MeshSeqCodecError.damaged }
      let end = cursor + blockLength

      if blockLength > 0 {
        try applyExtensionBlock(
          type: type,
          bytes: bytes,
          start: cursor,
          end: end,
          song: &song,
          pending: &pending,
          patternSteps: patternSteps,
          totalExpandedEvents: &totalExpandedEvents,
          maxTotalExpandedEvents: maxTotalExpandedEvents
        )
      }
      cursor = end
    }

    finalizeExtensions(pending, on: &song)
  }

  private static func applyExtensionBlock(
    type: UInt8,
    bytes: [UInt8],
    start: Int,
    end: Int,
    song: inout MeshSeqSong,
    pending: inout PendingExtensions,
    patternSteps: Int,
    totalExpandedEvents: inout Int,
    maxTotalExpandedEvents: Int?
  ) throws {
    let blockLength = end - start
    switch type {
    case extArrange:
      try applyArrangeBlock(bytes: bytes, start: start, end: end, patternSteps: patternSteps, song: &song)

    case extVoices:
      try applyVoicesBlock(
        bytes: bytes,
        start: start,
        end: end,
        song: &song,
        totalExpandedEvents: &totalExpandedEvents,
        maxTotalExpandedEvents: maxTotalExpandedEvents
      )

    case extLevels:
      for idx in start..<end {
        pending.levels[Int(bytes[idx] >> 4)] = Int(bytes[idx] & 15)
      }

    case extSoft:
      var blockCursor = start
      while blockCursor < end {
        let patternIndex = Int(bytes[blockCursor])
        blockCursor += 1
        pending.soft[patternIndex] = try readDrumPattern(
          bytes: bytes,
          cursor: &blockCursor,
          limit: end,
          patternSteps: patternSteps
        )
      }

    case extPickup:
      let q = Int(bytes[start])
      if q >= 1, q < song.barSteps {
        song.pickupSteps = q
      }

    case extGroups:
      var blockCursor = start
      while blockCursor + 1 < end {
        pending.groups.append(Int(bytes[blockCursor]) | (Int(bytes[blockCursor + 1]) << 8))
        blockCursor += 2
      }

    case extMessage:
      song.message = MeshSeqTextCleaner.cleanMessage(Data(bytes[start..<end]))

    case extSwing:
      let amount = Int(bytes[start])
      if amount > 0 {
        song.swingAmount = min(amount, MeshSeqSong.maxSwing)
        if blockLength >= 2, bytes[start + 1] == 1 {
          song.swingSixteenths = true
        }
      }

    case extGlide:
      if blockLength >= 2 {
        pending.glideMask |= Int(bytes[start]) | (Int(bytes[start + 1]) << 8)
      }

    case extFast:
      var blockCursor = start
      while blockCursor + 1 < end {
        pending.fastArps.append((voiceIndex: Int(bytes[blockCursor]), stepMs: Int(bytes[blockCursor + 1])))
        blockCursor += 2
      }

    default:
      break
    }
  }

  private static func applyArrangeBlock(
    bytes: [UInt8],
    start: Int,
    end: Int,
    patternSteps: Int,
    song: inout MeshSeqSong
  ) throws {
    let extraCount = Int(bytes[start])
    guard extraCount <= MeshSeqSong.maxPatterns - 1 else { throw MeshSeqCodecError.damaged }
    var blockCursor = start + 1
    var extraPatterns: [MeshSeqDrumPattern] = []
    for _ in 0..<extraCount {
      try extraPatterns.append(readDrumPattern(
        bytes: bytes,
        cursor: &blockCursor,
        limit: end,
        patternSteps: patternSteps
      ))
    }
    var order: [Int] = []
    while blockCursor < end {
      let runByte = bytes[blockCursor]
      blockCursor += 1
      let patternIndex = Int(runByte >> 5)
      let runLength = Int(runByte & 31) + 1
      let resolved = patternIndex <= extraCount ? patternIndex : 0
      for _ in 0..<runLength {
        order.append(resolved)
      }
    }
    song.drums.patterns = [song.drums.patterns[0]] + extraPatterns
    song.drums.order = order
  }

  private static func applyVoicesBlock(
    bytes: [UInt8],
    start: Int,
    end: Int,
    song: inout MeshSeqSong,
    totalExpandedEvents: inout Int,
    maxTotalExpandedEvents: Int?
  ) throws {
    let mask = bytes[start]
    var blockCursor = start + 1
    for k in 0..<8 where (mask & (1 << k)) != 0 {
      let voiceIndex = k + 2
      while song.voices.count <= voiceIndex {
        let idx = song.voices.count
        let defaults = extraVoiceDefaults[(idx - 2) % extraVoiceDefaults.count]
        song.voices.append(MeshSeqVoice(lowestNote: defaults.0, instrument: defaults.1))
      }
      song.voices[voiceIndex] = try readVoice(
        bytes: bytes,
        cursor: &blockCursor,
        limit: end,
        totalExpandedEvents: &totalExpandedEvents,
        maxTotalExpandedEvents: maxTotalExpandedEvents
      )
    }
  }

  private static func playedFastArpMilliseconds(_ raw: Int) -> Int {
    if raw == 0 { return MeshSeqSong.defaultFastArpMs }
    if raw < MeshSeqSong.minimumFastArpMs { return MeshSeqSong.minimumFastArpMs }
    return raw
  }

  private static func finalizeExtensions(_ pending: PendingExtensions, on song: inout MeshSeqSong) {
    for (part, level) in pending.levels where level < MeshSeqSong.fullLevel {
      if part == 15 {
        song.drums.level = level
      } else if part >= 0, part < song.voices.count {
        song.voices[part].level = level
      }
    }

    var inGroup = Set<Int>()
    var groups: [[Int]] = []
    for mask in pending.groups {
      var members: [Int] = []
      for k in 0..<MeshSeqSong.maxVoices {
        if (mask & (1 << k)) != 0, k < song.voices.count, !song.voices[k].notes.isEmpty, !inGroup.contains(k) {
          members.append(k)
        }
      }
      if members.count >= 2 {
        members.forEach { inGroup.insert($0) }
        groups.append(members)
      }
    }
    song.voiceGroups = groups

    for k in 0..<song.voices.count where (pending.glideMask & (1 << k)) != 0 && !song.voices[k].notes.isEmpty {
      song.voices[k].glide = true
    }

    for entry in pending.fastArps {
      if let group = groups.first(where: { $0.contains(entry.voiceIndex) }),
         let first = group.first,
         song.voices[first].fastArpMs == nil {
        song.voices[first].fastArpMs = playedFastArpMilliseconds(entry.stepMs)
      }
    }

    var softPatterns = Array(repeating: MeshSeqDrumPattern(), count: song.drums.patterns.count)
    for (patternIndex, rawSoft) in pending.soft where patternIndex >= 0 && patternIndex < song.drums.patterns.count {
      let realHits = song.drums.patterns[patternIndex].hitsBySound
      var filtered = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
      for sound in 0..<MeshSeqDrumPattern.soundCount {
        let validSet = Set(realHits[sound])
        filtered[sound] = rawSoft.hitsBySound[sound].filter { validSet.contains($0) }
      }
      softPatterns[patternIndex] = MeshSeqDrumPattern(hitsBySound: filtered)
    }
    song.drums.softPatterns = softPatterns
  }
}
