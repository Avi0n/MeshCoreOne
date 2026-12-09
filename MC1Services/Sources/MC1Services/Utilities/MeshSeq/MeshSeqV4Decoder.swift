import Foundation

public enum MeshSeqV4Decoder: Sendable {
  public static let supportedRevision = 4
  public static let defaultSynchronousEventCap = 65535
  private static let maxEventsPerVoice = 65535
  private static let spanSemitones = 29
  private static let maxMidiNote = 127
  private static let maxLowestNote = maxMidiNote + 1 - spanSemitones // 99
  private static let repeatCode = 30
  private static let tieCode = 31
  private static let coreVoiceCount = 2
  private static let minimumHeaderBytes = 3
  private static let tempoOffset = 40
  private static let durationTable = [1, 2, 3, 4, 6, 8, 12, 16]
  static let waveformBarCount = 48

  static let extArrange: UInt8 = 1
  static let extVoices: UInt8 = 2
  static let extLevels: UInt8 = 3
  static let extSoft: UInt8 = 4
  static let extPickup: UInt8 = 5
  static let extGroups: UInt8 = 6
  static let extMessage: UInt8 = 7
  static let extSwing: UInt8 = 8
  static let extGlide: UInt8 = 9
  static let extFast: UInt8 = 10
  static let extraVoiceDefaults: [(Int, Int)] = [
    (60, 4), (48, 89), (60, 11), (60, 73), (48, 48), (60, 56), (28, 33), (48, 24)
  ]
  private static let coreVoiceDefaults: [(Int, Int)] = [(60, 81), (31, 38)]

  public static func decode(
    payload data: Data,
    maxTotalExpandedEvents: Int? = nil
  ) throws -> MeshSeqSong {
    let bytes = Array(data)
    let header = try parseHeader(bytes)
    var cursor = header.bodyStart
    var song = header.song
    var totalExpandedEvents = 0

    for voiceIndex in 0..<Self.coreVoiceCount {
      if (header.partsFlags & (1 << voiceIndex)) != 0 {
        song.voices[voiceIndex] = try readVoice(
          bytes: bytes,
          cursor: &cursor,
          limit: bytes.count,
          totalExpandedEvents: &totalExpandedEvents,
          maxTotalExpandedEvents: maxTotalExpandedEvents
        )
      }
    }

    let patternSteps = song.patternSteps
    if (header.partsFlags & 0x04) != 0 {
      song.drums.patterns[0] = try readDrumPattern(
        bytes: bytes,
        cursor: &cursor,
        limit: bytes.count,
        patternSteps: patternSteps
      )
    }

    if (header.partsFlags & 0x10) != 0 {
      try parseExtensions(
        bytes: bytes,
        cursor: &cursor,
        song: &song,
        patternSteps: patternSteps,
        totalExpandedEvents: &totalExpandedEvents,
        maxTotalExpandedEvents: maxTotalExpandedEvents
      )
    } else if cursor < bytes.count {
      throw MeshSeqCodecError.damaged
    }

    guard song.totalSteps > 0 else { throw MeshSeqCodecError.damaged }
    let straightSeconds = Double(song.totalSteps) * MeshSeqSong.secondsPerMinute
      / Double(song.bpm) / Double(song.stepsPerQuarter)
    guard straightSeconds <= MeshSeqSong.maxSequenceSeconds else { throw MeshSeqCodecError.damaged }

    return song
  }

  /// Fast O(payload bytes) Type 7 message extraction without LZ decompression or drum expansion.
  public static func extractTitleMessage(from data: Data) -> String? {
    let bytes = Array(data)
    guard let header = try? parseHeader(bytes) else { return nil }
    guard (header.partsFlags & 0x10) != 0 else { return nil }
    var cursor = header.bodyStart

    for voiceIndex in 0..<Self.coreVoiceCount where (header.partsFlags & (1 << voiceIndex)) != 0 {
      guard cursor + 3 <= bytes.count else { return nil }
      cursor += 2
      guard let count = try? readVarint(bytes: bytes, cursor: &cursor, limit: bytes.count),
            cursor + count <= bytes.count else { return nil }
      cursor += count
    }

    if (header.partsFlags & 0x04) != 0 {
      guard cursor < bytes.count else { return nil }
      let mask = bytes[cursor]
      cursor += 1
      let bytesPerSound = (header.song.patternSteps + 7) / 8
      let skip = mask.nonzeroBitCount * bytesPerSound
      guard cursor + skip <= bytes.count else { return nil }
      cursor += skip
    }

    while cursor < bytes.count {
      guard cursor + 2 <= bytes.count else { return nil }
      let type = bytes[cursor]
      cursor += 1
      guard let length = try? readVarint(bytes: bytes, cursor: &cursor, limit: bytes.count),
            cursor + length <= bytes.count else { return nil }
      if type == extMessage, length > 0 {
        return MeshSeqTextCleaner.cleanMessage(Data(bytes[cursor..<(cursor + length)]))
      }
      cursor += length
    }
    return nil
  }

  public static func decodeSummary(from data: Data, canonicalText: String) throws -> MeshSeqSummary {
    do {
      let song = try decode(payload: data, maxTotalExpandedEvents: defaultSynchronousEventCap)
      return makeSummary(song: song, payloadByteCount: data.count, canonicalText: canonicalText)
    } catch MeshSeqCodecError.damaged {
      throw MeshSeqCodecError.damaged
    } catch MeshSeqCodecError.unsupported {
      throw MeshSeqCodecError.unsupported
    } catch {
      let song = try decodeHeaderOnly(from: data)
      return makeSummary(song: song, payloadByteCount: data.count, canonicalText: canonicalText)
    }
  }

  // MARK: - Private Parsing Helpers

  private enum InternalCapError: Error {
    case exceededTotalEventCap
  }

  struct HeaderParse {
    var song: MeshSeqSong
    let partsFlags: UInt8
    let bodyStart: Int
  }

  static func parseHeader(_ bytes: [UInt8]) throws -> HeaderParse {
    guard bytes.count >= minimumHeaderBytes else { throw MeshSeqCodecError.damaged }
    let rev = Int(bytes[0] >> 4)
    let spq = Int(bytes[0] & 0x0F)
    guard spq > 0 else { throw MeshSeqCodecError.damaged }
    if rev > supportedRevision { throw MeshSeqCodecError.unsupported }
    if rev < supportedRevision { throw MeshSeqCodecError.damaged }

    let bpm = Int(bytes[1]) + tempoOffset
    let parts = bytes[2]
    let drumBars = Int((parts >> 5) & 3) + 1
    let hasLoopFlag = (parts & 0x80) != 0
    var cursor = minimumHeaderBytes
    var customBarSteps: Int?
    if (parts & 0x08) != 0 {
      guard cursor < bytes.count else { throw MeshSeqCodecError.damaged }
      let barByte = Int(bytes[cursor])
      guard barByte > 0 else { throw MeshSeqCodecError.damaged }
      customBarSteps = barByte
      cursor += 1
    }

    let initialVoices = (0..<coreVoiceCount).map {
      MeshSeqVoice(lowestNote: coreVoiceDefaults[$0].0, instrument: coreVoiceDefaults[$0].1)
    }
    let song = MeshSeqSong(
      stepsPerQuarter: spq,
      bpm: bpm,
      customBarSteps: customBarSteps,
      hasLoopFlag: hasLoopFlag,
      voices: initialVoices,
      drums: MeshSeqDrums(bars: drumBars)
    )
    return HeaderParse(song: song, partsFlags: parts, bodyStart: cursor)
  }

  static func readVarint(bytes: [UInt8], cursor: inout Int, limit: Int) throws -> Int {
    guard cursor < limit else { throw MeshSeqCodecError.damaged }
    let first = bytes[cursor]
    cursor += 1
    if (first & 0x80) == 0 {
      return Int(first)
    }
    guard cursor < limit else { throw MeshSeqCodecError.damaged }
    let second = bytes[cursor]
    cursor += 1
    guard (second & 0x80) == 0 else { throw MeshSeqCodecError.damaged }
    return Int(first & 0x7F) | (Int(second) << 7)
  }

  static func readVoice(
    bytes: [UInt8],
    cursor: inout Int,
    limit: Int,
    totalExpandedEvents: inout Int,
    maxTotalExpandedEvents: Int?
  ) throws -> MeshSeqVoice {
    guard cursor + 3 <= limit else { throw MeshSeqCodecError.damaged }
    let lowest = Int(bytes[cursor])
    let instrument = Int(bytes[cursor + 1] & 0x7F)
    cursor += 2
    guard lowest <= maxLowestNote else { throw MeshSeqCodecError.damaged }
    let eventByteCount = try readVarint(bytes: bytes, cursor: &cursor, limit: limit)
    guard cursor + eventByteCount <= limit else { throw MeshSeqCodecError.damaged }

    let end = cursor + eventByteCount
    var events: [(code: Int, steps: Int)] = []
    var j = cursor
    while j < end {
      let byte = bytes[j]
      let code = Int(byte >> 3)
      let durationIndex = Int(byte & 0x07)
      j += 1
      if code == repeatCode {
        guard j < end else { throw MeshSeqCodecError.damaged }
        let y = bytes[j]
        j += 1
        let count: Int
        let distance: Int
        if (y & 0x80) != 0 {
          guard j < end else { throw MeshSeqCodecError.damaged }
          let z = bytes[j]
          j += 1
          count = ((durationIndex << 6) | (Int(y >> 1) & 63)) + 2
          distance = ((Int(y & 1) << 8) | Int(z)) + 1
        } else {
          count = ((durationIndex << 1) | Int((y >> 6) & 1)) + 2
          distance = Int(y & 63) + 1
        }
        let fromIndex = events.count - distance
        guard fromIndex >= 0 else { throw MeshSeqCodecError.damaged }
        if events.count + count > maxEventsPerVoice { throw MeshSeqCodecError.damaged }
        if let maxTotal = maxTotalExpandedEvents, totalExpandedEvents + count > maxTotal {
          throw InternalCapError.exceededTotalEventCap
        }
        for q in 0..<count {
          events.append(events[fromIndex + q])
        }
        totalExpandedEvents += count
      } else {
        if events.count + 1 > maxEventsPerVoice { throw MeshSeqCodecError.damaged }
        if let maxTotal = maxTotalExpandedEvents, totalExpandedEvents + 1 > maxTotal {
          throw InternalCapError.exceededTotalEventCap
        }
        events.append((code: code, steps: durationTable[durationIndex]))
        totalExpandedEvents += 1
      }
    }
    cursor = end

    var notes: [MeshSeqNote] = []
    var currentStep = 0
    var hasLastNote = false
    for event in events {
      if event.code == tieCode {
        if hasLastNote, !notes.isEmpty {
          let last = notes[notes.count - 1]
          notes[notes.count - 1] = MeshSeqNote(
            startStep: last.startStep,
            lengthSteps: last.lengthSteps + event.steps,
            pitch: last.pitch
          )
        }
      } else if event.code > 0 {
        notes.append(MeshSeqNote(startStep: currentStep, lengthSteps: event.steps, pitch: lowest + event.code - 1))
        hasLastNote = true
      } else {
        hasLastNote = false
      }
      currentStep += event.steps
    }
    let lastNoteEnd = notes.reduce(0) { max($0, $1.startStep + $1.lengthSteps) }
    let endStep = currentStep > lastNoteEnd ? currentStep : 0
    return MeshSeqVoice(lowestNote: lowest, instrument: instrument, notes: notes, endStep: endStep)
  }
}
