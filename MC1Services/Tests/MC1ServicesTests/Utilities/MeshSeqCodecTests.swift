import Foundation
@testable import MC1Services
import Testing

struct MeshSeqCodecTests {
  private static let kitNames = [
    "kick", "snare", "closed hat", "open hat", "clap", "low block", "high block", "crash"
  ]
  private static let letters = Array("ABCDEFGH")

  @Test
  func `passes all 55 official meshseq test vectors`() throws {
    let fixtureURL = try #require(Bundle.module.url(
      forResource: "meshseq-test-vectors",
      withExtension: "json",
      subdirectory: "Fixtures"
    ))
    let data = try Data(contentsOf: fixtureURL)
    let root = try JSONDecoder().decode(VectorFile.self, from: data)
    #expect(root.vectors.count == 55)

    for vector in root.vectors {
      let payload: Data
      if let text = vector.text {
        let cleaned = MeshSeqTextCleaner.cleanText(text)
        #expect(cleaned.hasPrefix(MeshSeqCodec.textPrefix), Comment(rawValue: vector.name))
        let body = String(cleaned.dropFirst(MeshSeqCodec.textPrefix.count))
        if vector.expect.error != nil {
          guard let decoded = try? Base91.decode(body), Base91.encode(decoded) == body else { continue }
          payload = decoded
        } else {
          payload = try Base91.decode(body)
        }
      } else if let hex = vector.hex {
        payload = try #require(Data(hexString: hex), Comment(rawValue: vector.name))
      } else {
        Issue.record("Vector \(vector.name) had neither text nor hex")
        continue
      }

      if let expectedError = vector.expect.error {
        do {
          _ = try MeshSeqV4Decoder.decode(payload: payload)
          Issue.record("Expected error (\(expectedError)) for vector \(vector.name)")
        } catch {
          // Expected rejection
        }
        continue
      }

      let song = try MeshSeqV4Decoder.decode(payload: payload)
      let revision = Int(payload[0] >> 4)
      try assertSong(song, revision: revision, matches: vector.expect, name: vector.name)
    }
  }

  @Test
  func `cleanText normalizes curly quotes ellipsis and strips invisible whitespace`() {
    let input = " \u{201C}sq1:\u{2026}#fKA\u{00A0}\u{200B}\n\u{FEFF}yc\u{02BA}\u{201D} "
    #expect(MeshSeqTextCleaner.cleanText(input) == "\"sq1:...#fKAyc\"\"")
  }

  @Test
  func `standalone token keeps canonical songs and leaves other text alone`() throws {
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    #expect(MeshSeqCodec.isMeshSeqText("sq1: check this out!") == false)
    #expect(MeshSeqCodec.content(from: "sq1: check this out!") == nil)
    #expect(MeshSeqCodec.isMeshSeqText("sq1: @[Alice] listen") == false)
    #expect(MeshSeqCodec.isMeshSeqText("sq1: #fKAyc7W0pXd1Em&+\"uJPY\"") == false)
    #expect(MeshSeqCodec.isMeshSeqText(ringtone) == true)
    #expect(try MeshSeqCodec.canonicalText(from: ringtone) == ringtone)
    #expect(MeshSeqCodec.isMeshSeqText("sq1:invalid\\") == false)
    #expect(MeshSeqCodec.content(from: "sq1:invalid\\") == nil)
    #expect(MeshSeqCodec.isMeshSeqText("sq1:invalid!") == false)
    #expect(MeshSeqCodec.content(from: "sq1:invalid!") == nil)
    #expect(MeshSeqCodec.isMeshSeqText("sq1:hello") == false)
    #expect(MeshSeqCodec.content(from: "sq1:hello") == nil)
    #expect(MeshSeqCodec.findSequences(in: "sq1:hello").isEmpty)
    #expect(MeshSeqCodec.isMeshSeqText("sq1:check") == false)
    #expect(MeshSeqCodec.content(from: "sq1:check") == nil)

    // Pasted / strict API rejects trailing punctuation, whereas chat scanner strips one trailing mark.
    let punctuated = ringtone + "."
    #expect(MeshSeqCodec.isMeshSeqText(punctuated) == false)
    #expect(throws: MeshSeqCodecError.damaged) {
      _ = try MeshSeqCodec.canonicalText(from: punctuated)
    }
    let parsedPunctuated = try #require(MeshSeqCodec.parseChatMessage(punctuated))
    #expect(parsedPunctuated.isPureSequenceMessage == true)
    #expect(parsedPunctuated.matches.count == 1)
    #expect(parsedPunctuated.matches[0].canonicalText == ringtone)
    #expect(MeshSeqCodec.content(from: punctuated) != nil)

    // Damaged / unsupported canonical tokens remain ordinary text for pasted/chat UI APIs,
    // while direct throwing codec entry points preserve .unsupported / .damaged errors.
    let unsupported = MeshSeqCodec.textPrefix + Base91.encode(Data([0x54, 0x50, 0x01, 60, 4, 1, 0x08]))
    #expect(MeshSeqCodec.isMeshSeqText(unsupported) == false)
    #expect(MeshSeqCodec.content(from: unsupported) == nil)
    #expect(MeshSeqCodec.findSequences(in: unsupported).isEmpty)
    #expect(throws: MeshSeqCodecError.unsupported) {
      _ = try MeshSeqCodec.decodeSong(from: unsupported)
    }

    let empty = MeshSeqCodec.textPrefix + Base91.encode(Data([0x44, 0x50, 0x80]))
    #expect(MeshSeqCodec.isMeshSeqText(empty) == false)
    #expect(MeshSeqCodec.content(from: empty) == nil)
    #expect(MeshSeqCodec.findSequences(in: empty).isEmpty)
    #expect(throws: MeshSeqCodecError.damaged) {
      _ = try MeshSeqCodec.validatedRawPayload(fromText: empty)
    }
  }

  @Test
  func `empty sequences are damaged and empty groups stay finite on a playable song`() throws {
    #expect(throws: MeshSeqCodecError.damaged) {
      try MeshSeqV4Decoder.decode(payload: Data([0x44, 0x50, 0x80]))
    }

    let emptyGroupPayload = Data([0x44, 0x50, 0x11, 60, 0x00, 0x02, 0x07, 0x07, 0x06, 0x04, 0x00, 0x00, 0x01, 0x00])
    let emptyGroupSong = try MeshSeqV4Decoder.decode(payload: emptyGroupPayload)
    let mix = emptyGroupSong.mixFactors()
    #expect(emptyGroupSong.voiceGroups.isEmpty)
    #expect(emptyGroupSong.totalSteps > 0)
    #expect(mix.busGain.isFinite)
    let sharesAreFinite = mix.voiceShare.allSatisfy(\.isFinite)
    #expect(sharesAreFinite)
  }

  @Test
  func `sub-second loop bit stays off until the listener turns it on`() throws {
    let payload = Data([0x44, 0x50, 0x81, 60, 81, 1, 0x08])
    let song = try MeshSeqV4Decoder.decode(payload: payload)
    #expect(song.hasLoopFlag == true)
    #expect(song.loopsByDefault == false)
    #expect(song.durationSeconds < MeshSeqSong.minLoopSeconds)
    let summary = try MeshSeqV4Decoder.decodeSummary(
      from: payload,
      canonicalText: MeshSeqCodec.textPrefix + Base91.encode(payload)
    )
    #expect(summary.loopByDefault == false)
    #expect(summary.isPlayable == true)

    // At exactly 1.0s (4 steps * 0.25s at 60 BPM [tempoOffset 40 + byte 20], 4 steps/quarter), loopByDefault is true.
    let oneSecondPayload = Data([0x44, 20, 0x81, 60, 81, 1, 0x0B])
    let oneSecondSong = try MeshSeqV4Decoder.decode(payload: oneSecondPayload)
    #expect(abs(oneSecondSong.durationSeconds - MeshSeqSong.minLoopSeconds) < 0.000_001)
    #expect(oneSecondSong.hasLoopFlag == true)
    #expect(oneSecondSong.loopsByDefault == true)
    let oneSecondSummary = try MeshSeqV4Decoder.decodeSummary(
      from: oneSecondPayload,
      canonicalText: MeshSeqCodec.textPrefix + Base91.encode(oneSecondPayload)
    )
    #expect(oneSecondSummary.loopByDefault == true)
  }

  @Test
  func `drums-only and rest-only sequences summarize without pitch-span overflow`() {
    // Official vector "extension 1: empty main pattern" (length_steps: 64, voices: [], drums present)
    let drumsOnly = "sq1:*t,B$A.F{W$AB8UqEA;vIA|L$A"
    guard case let .sequence(drumsSummary) = MeshSeqCodec.content(from: drumsOnly) else {
      Issue.record("Expected sequence summary for drums-only vector")
      return
    }
    #expect(drumsSummary.isPlayable == true)
    #expect(drumsSummary.waveformBars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(drumsSummary.waveformBars.contains { $0 > 0 })

    // Rest-only voice: partMask=0x01, voice 1 lowest=60 instrument=0 eventBytes=2 events=[0x07, 0x07] (32 rest steps)
    let restOnlyPayload = Data([0x44, 0x50, 0x01, 60, 0x00, 0x02, 0x07, 0x07])
    let restOnly = MeshSeqCodec.textPrefix + Base91.encode(restOnlyPayload)
    guard case let .sequence(restSummary) = MeshSeqCodec.content(from: restOnly) else {
      Issue.record("Expected sequence summary for rest-only voice")
      return
    }
    #expect(restSummary.isPlayable == true)
    #expect(restSummary.waveformBars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(restSummary.waveformBars.allSatisfy { $0 == 0 })
  }

  @Test
  func `waveform bars reflect active note/drum energy and zero out rests`() {
    let vectorOne = "sq1:*t8\"zcpZQh1X81[S.J_o,xURd)c@c#YqemzKyC;ClB;7?B"
    guard case let .sequence(summary) = MeshSeqCodec.content(from: vectorOne) else {
      Issue.record("Expected sequence summary for core vector")
      return
    }
    #expect(summary.waveformBars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(summary.waveformBars.allSatisfy { $0 >= 0 && $0 <= 1 })
    #expect(summary.waveformBars.max() == 1)
    #expect((summary.waveformBars.min() ?? 1) < 0.4)

    let noteThenRestPayload = Data([0x44, 0x50, 0x01, 60, 81, 2, 0x08, 0x07])
    guard case let .sequence(tailRest) = MeshSeqCodec.content(from: MeshSeqCodec.textPrefix + Base91.encode(noteThenRestPayload)) else {
      Issue.record("Expected sequence summary for note-then-rest sequence")
      return
    }
    #expect(tailRest.waveformBars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(tailRest.waveformBars.first == 1)
    #expect(tailRest.waveformBars.last == 0)
  }

  @Test
  func `waveform bars rank a low sine under a harmonic bass and a higher sine`() throws {
    // 48 steps, one step per bar. Voice 1 is a sine: C2, rest, MIDI 64.
    // Voice 2 is the harmonic bass: rest, C2, rest. Onset bars are 0, 16, and 32.
    let payload = Data([
      0x44, 0x50, 0x03,
      36, 8, 3, 0x0F, 0x07, 0xEF,
      36, 0, 3, 0x07, 0x0F, 0x07,
    ])
    let summary = try MeshSeqV4Decoder.decodeSummary(
      from: payload,
      canonicalText: MeshSeqCodec.textPrefix
    )
    let bars = summary.waveformBars
    try #require(bars.count == MeshSeqV4Decoder.waveformBarCount)
    let lowSine = bars[0]
    let harmonicBass = bars[16]
    let highSine = bars[32]
    #expect(highSine > harmonicBass)
    #expect(harmonicBass > lowSine)
    #expect(lowSine < highSine * 0.35)
  }

  @Test
  func `waveform bars draw a kick shorter than a snare`() throws {
    // Drums only, one bar of 16 steps. Kick on step 0, snare on step 8.
    let payload = Data([
      0x44, 0x50, 0x04,
      0x03, 0x01, 0x00, 0x00, 0x01,
    ])
    let summary = try MeshSeqV4Decoder.decodeSummary(
      from: payload,
      canonicalText: MeshSeqCodec.textPrefix
    )
    let bars = summary.waveformBars
    try #require(bars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(bars[24] > bars[0])
  }

  @Test
  func `extractTitleMessage reads Type 7 without full LZ decode`() throws {
    let fixtureURL = try #require(Bundle.module.url(
      forResource: "meshseq-test-vectors",
      withExtension: "json",
      subdirectory: "Fixtures"
    ))
    let root = try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: fixtureURL))
    for vector in root.vectors where vector.expect.error == nil {
      guard let text = vector.text else { continue }
      #expect(MeshSeqCodec.extractTitleMessage(from: text) == vector.expect.message)
    }
  }

  @Test
  func `10-voice LZ bomb stays bounded in summary decode without false damaged rejection`() throws {
    // Voice 1 (2 bytes + 1 note + two long repeats -> 1,027 events)
    // Extension 2 adds voices 3..10 each expanding to >10,000 events (total >80,000 > 65,535 cap)
    var payload = Data([0x44, 0x50, 0x11]) // voice 1 + extensions
    func singleVoiceBytes() -> [UInt8] {
      // 1 note event (code 1, dur 0 -> 0x08), then 20 long repeats of 513 events distance 1:
      // 513 = (L=513 => x=511 => d=7, y=0x80 | (63<<1) | 0 = 0xFE, z=0) -> [0xF7, 0xFE, 0x00]
      var events: [UInt8] = [0x08]
      for _ in 0..<20 {
        events.append(contentsOf: [0xF7, 0xFE, 0x00])
      }
      return [60, 81, UInt8(events.count)] + events
    }
    let v = singleVoiceBytes()
    payload.append(contentsOf: v)
    var ext2: [UInt8] = [0xFF] // voices 3..10 all present
    for _ in 0..<8 {
      ext2.append(contentsOf: v)
    }
    // varint ext2 length
    let len = ext2.count
    let lenBytes: [UInt8] = len < 128 ? [UInt8(len)] : [0x80 | UInt8(len & 0x7F), UInt8(len >> 7)]
    payload.append(contentsOf: [2] + lenBytes + ext2)
    let title = Array("bomb test".utf8)
    payload.append(contentsOf: [7, UInt8(title.count)] + title)

    let summary = try MeshSeqV4Decoder.decodeSummary(
      from: payload,
      canonicalText: "sq1:" + Base91.encode(payload)
    )
    #expect(summary.message == "bomb test")
    #expect(summary.bpm == 120)
  }

  @Test
  func `extension 10 supports out-of-order blocks, duplicates, odd trailing byte, mix factors, and summary bars`() throws {
    var payload = Data([0x44, 0x50, 0x13])
    payload.append(contentsOf: [60, 80, 2, 0x05, 0x0D])
    payload.append(contentsOf: [64, 80, 2, 0x0D, 0x0D])
    payload.append(contentsOf: [10, 5, 1, 35, 0, 50, 0x99])
    payload.append(contentsOf: [6, 2, 0x03, 0x00])

    let song = try MeshSeqV4Decoder.decode(payload: payload)
    #expect(song.voiceGroups == [[0, 1]])
    #expect(song.voices[0].fastArpMs == 35)
    #expect(song.voices[1].fastArpMs == nil)

    let mix = song.mixFactors()
    #expect(mix.busGain == 1.0)
    #expect(mix.voiceShare == [1.0, 0.0])

    let summary = try MeshSeqV4Decoder.decodeSummary(
      from: payload,
      canonicalText: MeshSeqCodec.textPrefix + Base91.encode(payload)
    )
    #expect(summary.waveformBars.count == MeshSeqV4Decoder.waveformBarCount)
    #expect(summary.waveformBars.first ?? 0 > 0)

    var repeated = Data([0x44, 0x50, 0x11, 60, 81, 1, 0x08])
    repeated.append(contentsOf: [10, 0, 10, 2, 0, 35])
    #expect(throws: MeshSeqCodecError.damaged) {
      try MeshSeqV4Decoder.decode(payload: repeated)
    }
    let tooManyPatterns = try #require(Data(
      hexString: "446e1d0e3c51062b43542b436407010110045515010108"
    ))
    #expect(throws: MeshSeqCodecError.damaged) {
      try MeshSeqV4Decoder.decode(payload: tooManyPatterns)
    }
  }

  // MARK: - Conformance Assertion Helpers

  private func assertSong(
    _ song: MeshSeqSong,
    revision: Int,
    matches expect: VectorExpect,
    name: String
  ) throws {
    let comment = Comment(rawValue: name)
    #expect(revision == expect.revision, comment)
    #expect(song.stepsPerQuarter == expect.grid, comment)
    #expect(song.bpm == expect.bpm, comment)
    #expect(song.barSteps == expect.bar_steps, comment)
    #expect(song.totalSteps == expect.length_steps, comment)
    #expect(song.hasLoopFlag == (expect.loop ?? false), comment)
    #expect((song.leadSteps > 0 ? song.pickupSteps : nil) == expect.pickup, comment)
    let groups1Based = song.voiceGroups.isEmpty ? nil : song.voiceGroups.map { $0.map { $0 + 1 } }
    #expect(groups1Based == expect.groups, comment)
    #expect(song.message == expect.message, comment)
    #expect((song.swingAmount > 0 ? song.swingAmount : nil) == expect.swing, comment)
    #expect((song.swingSixteenths ? true : nil) == expect.swing16, comment)

    let actualFastArp: [VectorFastArp] = song.voiceGroups.compactMap { group in
      guard let first = group.first, let ms = song.voices[first].fastArpMs else { return nil }
      let held = MeshSeqSong.heldSegments(from: group.flatMap { song.voices[$0].notes }).map {
        VectorHeldSegment(startStep: $0.startStep, lengthSteps: $0.lengthSteps, pitches: $0.pitches)
      }
      return VectorFastArp(group: first + 1, ms: ms, held: held)
    }
    #expect((actualFastArp.isEmpty ? nil : actualFastArp) == expect.fast_arp, comment)

    let activeVoices = song.voices.enumerated().compactMap { index, voice -> (Int, MeshSeqVoice)? in
      guard !voice.notes.isEmpty || voice.endStep > 0 else { return nil }
      return (index + 1, voice)
    }
    let expectedVoices = expect.voices ?? []
    #expect(activeVoices.count == expectedVoices.count, comment)

    for ((voiceNum, voice), expVoice) in zip(activeVoices, expectedVoices) {
      #expect(voiceNum == expVoice.voice, comment)
      #expect(voice.instrument == expVoice.instrument, comment)
      #expect(voice.lowestNote == expVoice.lowest, comment)
      #expect(voice.level == expVoice.level, comment)
      let sortedNotes = voice.notes.sorted { lhs, rhs in
        if lhs.startStep != rhs.startStep { return lhs.startStep < rhs.startStep }
        if lhs.lengthSteps != rhs.lengthSteps { return lhs.lengthSteps < rhs.lengthSteps }
        return lhs.pitch < rhs.pitch
      }
      let actualNotes = sortedNotes.map { [$0.startStep, $0.lengthSteps, $0.pitch] }
      #expect(actualNotes == expVoice.notes, comment)
      let lastEnd = sortedNotes.reduce(0) { max($0, $1.startStep + $1.lengthSteps) }
      let endsAt = voice.endStep > lastEnd ? voice.endStep : nil
      #expect(endsAt == expVoice.ends_at, comment)

      if let expectedSwung = expVoice.swung_starts {
        let actualSwung = sortedNotes.map { song.swungStep($0.startStep) }
        #expect(actualSwung.count == expectedSwung.count, comment)
        for (a, b) in zip(actualSwung, expectedSwung) {
          #expect(abs(a - b) < 1e-9, comment)
        }
      }
      if let expectedGlides = expVoice.glides_from {
        var copy = song
        copy.voices[voiceNum - 1].notes = sortedNotes
        let actualGlides = copy.glideFromPitches(for: voiceNum - 1)
        #expect(actualGlides == expectedGlides, comment)
        #expect(voice.glide == (expVoice.glide ?? false), comment)
      }
    }

    let hits = song.drumEvents()
    let patternSteps = song.patternSteps
    let hasPatternHits = song.drums.patterns.contains { $0.hasHits(within: patternSteps) }
    if let expDrums = expect.drums {
      #expect(hits.isEmpty == false || hasPatternHits, comment)
      #expect(song.drums.bars == expDrums.bars, comment)
      #expect(patternSteps == expDrums.pattern_steps, comment)
      #expect(song.drums.level == expDrums.level, comment)

      let rawOrder = song.drums.order.isEmpty ? [0] : song.drums.order
      let usedExtra = Array(Set(rawOrder.filter { $0 > 0 && $0 < song.drums.patterns.count })).sorted()
      let usedPatterns = [0] + usedExtra
      let orderString = String(rawOrder.map { pat in
        let mapped = pat == 0 ? 0 : (usedExtra.firstIndex(of: pat).map { $0 + 1 } ?? 0)
        return Self.letters[mapped]
      })
      #expect(orderString == expDrums.order, comment)

      #expect(usedPatterns.count == expDrums.patterns.count, comment)
      for (patIndex, expPat) in zip(usedPatterns, expDrums.patterns) {
        let actualMap = byKitMap(song.drums.patterns[patIndex], patternSteps: patternSteps)
        #expect(actualMap == expPat, comment)
      }
      #expect(usedPatterns.count == expDrums.soft.count, comment)
      for (patIndex, expSoft) in zip(usedPatterns, expDrums.soft) {
        let actualSoft = byKitMap(song.drums.softPatterns[patIndex], patternSteps: patternSteps)
        #expect(actualSoft == expSoft, comment)
      }
      let actualHits = hits.map { [$0.step, $0.sound, $0.isSoft ? 1 : 0] }
      #expect(actualHits == expDrums.hits, comment)
    } else {
      #expect(hits.isEmpty && !hasPatternHits, comment)
    }
  }

  private func byKitMap(_ pattern: MeshSeqDrumPattern, patternSteps: Int) -> [String: [Int]] {
    var result: [String: [Int]] = [:]
    for (sound, name) in Self.kitNames.enumerated() {
      let filtered = pattern.hitsBySound[sound].filter { $0 < patternSteps }.sorted()
      if !filtered.isEmpty {
        result[name] = filtered
      }
    }
    return result
  }

  @Test
  func `chat scanner strips single trailing punctuation on vectors, avoids sq1 colon traps, and cleans phone mangling`() throws {
    // Empty / single-punctuation bodies must never trap on slice bounds.
    for edge in ["sq1:", "check sq1:", "sq1:\u{200B}", "sq1:.", "sq1:!\u{200B}"] {
      #expect(MeshSeqCodec.findSequences(in: edge).isEmpty)
      #expect(MeshSeqCodec.parseChatMessage(edge) == nil)
      #expect(MeshSeqCodec.isMeshSeqText(edge) == false)
    }

    let fixtureURL = try #require(Bundle.module.url(
      forResource: "meshseq-test-vectors",
      withExtension: "json",
      subdirectory: "Fixtures"
    ))
    let root = try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: fixtureURL))

    // Verify phone-mangled vector 7 decodes via MeshSeqCodec.decodeSong.
    let mangled = try #require(root.vectors.first { $0.name.localizedStandardContains("phone-mangled") })
    let mangledText = try #require(mangled.text)
    let mangledSong = try MeshSeqCodec.decodeSong(from: mangledText)
    #expect(mangledSong.bpm == mangled.expect.bpm)

    // Verify leading/trailing invisible scalars clean cleanly on standalone pastes.
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    #expect(MeshSeqCodec.isMeshSeqText("\u{FEFF}\u{2060}\(ringtone)\u{200C}\u{001C}") == true)

    // Punctuated vector songs that still Base91 round-trip decode via V4-checked retry.
    let punctuationTargets: [(nameSubstring: String, punctuation: String)] = [
      ("extension 4", "."),
      ("traveler", "!"),
      ("party line", "!")
    ]
    for target in punctuationTargets {
      let vector = try #require(root.vectors.first { $0.name.localizedStandardContains(target.nameSubstring) })
      let vectorText = try #require(vector.text)
      let matches = MeshSeqCodec.findSequences(in: "Listen \(vectorText)\(target.punctuation)")
      #expect(matches.count == 1, Comment(rawValue: vector.name))
      #expect(matches.first?.canonicalText == MeshSeqTextCleaner.cleanText(vectorText), Comment(rawValue: vector.name))
    }
  }

  @Test
  func `chat scanner isolates mixed-prose sequences, multi-sequence tokens, and boundaries`() throws {
    let song1 = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    let mixed = try #require(MeshSeqCodec.parseChatMessage("check \(song1)! nice"))
    #expect(mixed.matches.count == 1)
    #expect(mixed.proseText == "check ! nice")
    #expect(mixed.isPureSequenceMessage == false)

    let multi = try #require(MeshSeqCodec.parseChatMessage("\(song1)\u{00A0}and\n\(song1)"))
    #expect(multi.matches.count == 2)
    #expect(multi.proseText == "and")
    #expect(multi.isPureSequenceMessage == false)

    #expect(MeshSeqCodec.findSequences(in: "x\(song1)").isEmpty)
    #expect(MeshSeqCodec.findSequences(in: "foo sq1:hello").isEmpty)

    let raw = try MeshSeqCodec.rawPayload(fromText: song1)
    var titledPayload = Data(raw)
    titledPayload[2] |= 0x10
    let titleBytes = Array("Traveler".utf8)
    titledPayload.append(7)
    titledPayload.append(UInt8(titleBytes.count))
    titledPayload.append(contentsOf: titleBytes)
    let titledSong = MeshSeqCodec.textPrefix + Base91.encode(titledPayload)

    #expect(MeshSeqCodec.displaySummaryText(for: "listen \(song1)", fallbackTitle: "Music sequence") == "listen ♪ Music sequence")
    #expect(MeshSeqCodec.displaySummaryText(for: "listen \(song1)", fallbackTitle: "♪") == "listen ♪")
    #expect(MeshSeqCodec.displaySummaryText(for: "listen \(titledSong)", fallbackTitle: "Music sequence") == "listen ♪ Traveler")
    #expect(MeshSeqCodec.displaySummaryText(for: "\(song1) \(titledSong)", fallbackTitle: "Music sequence") == "♪ Music sequence ♪ Traveler")

    let punctuatedInvisible = try #require(MeshSeqCodec.parseChatMessage("\(song1).\u{200B}"))
    #expect(punctuatedInvisible.isPureSequenceMessage == true)
    #expect(punctuatedInvisible.proseText == "")
  }

  @Test
  func `unicastDraftCanSend and TextCleaner edge cases`() {
    let ringtone = "sq1:#fKAyc7W0pXd1Em&+\"uJPY\""
    #expect(MeshSeqCodec.unicastDraftCanSend("plain text", maxBytes: 150) == nil)
    #expect(MeshSeqCodec.unicastDraftCanSend("sq1:hello", maxBytes: 150) == nil)
    #expect(MeshSeqCodec.unicastDraftCanSend("sq1:invalid!", maxBytes: 150) == nil)
    #expect(MeshSeqCodec.unicastDraftCanSend("\u{FEFF}\(ringtone)\u{200B}", maxBytes: 150) == true)
    #expect(MeshSeqCodec.unicastDraftCanSend(ringtone, maxBytes: 10) == false)
    let giant = MeshSeqCodec.textPrefix + Base91.encode(Data(repeating: 0x11, count: 300))
    #expect(MeshSeqCodec.unicastDraftCanSend(giant, maxBytes: 500) == false)

    #expect(MeshSeqTextCleaner.cleanMessage(Data("\u{FEFF}\u{00A0}\u{3000}".utf8)) == nil)
    #expect(MeshSeqTextCleaner.cleanName("\u{FEFF}\u{200E}\u{001F}  ") == "")
    let longDirty = "  \u{202E}Alice   " + String(repeating: "B", count: 40) + "\u{00A0}"
    let cleanedName = MeshSeqTextCleaner.cleanName(longDirty)
    #expect(cleanedName.unicodeScalars.count == MeshSeqTextCleaner.nameMaxCodePoints)
    #expect(cleanedName.hasPrefix("Alice B"))

    let paddedBeforeMax = String(repeating: "A", count: 39) + "\u{00A0}BCDE"
    #expect(MeshSeqTextCleaner.cleanMessage(Data(paddedBeforeMax.utf8)) == String(repeating: "A", count: 39))
  }
}

private struct VectorFile: Decodable {
  let vectors: [VectorCase]
}

private struct VectorCase: Decodable {
  let name: String
  let text: String?
  let hex: String?
  let expect: VectorExpect
}

private struct VectorExpect: Decodable {
  let error: String?
  let revision: Int?
  let grid: Int?
  let bpm: Int?
  let bar_steps: Int?
  let length_steps: Int?
  let loop: Bool?
  let pickup: Int?
  let groups: [[Int]]?
  let message: String?
  let swing: Int?
  let swing16: Bool?
  let fast_arp: [VectorFastArp]?
  let voices: [VectorVoice]?
  let drums: VectorDrums?
}

private struct VectorFastArp: Decodable, Equatable {
  let group: Int
  let ms: Int
  let held: [VectorHeldSegment]
}

private struct VectorHeldSegment: Decodable, Equatable {
  let startStep: Int
  let lengthSteps: Int
  let pitches: [Int]

  init(startStep: Int, lengthSteps: Int, pitches: [Int]) {
    self.startStep = startStep
    self.lengthSteps = lengthSteps
    self.pitches = pitches
  }

  init(from decoder: Decoder) throws {
    var container = try decoder.unkeyedContainer()
    self.startStep = try container.decode(Int.self)
    self.lengthSteps = try container.decode(Int.self)
    self.pitches = try container.decode([Int].self)
  }
}

private struct VectorVoice: Decodable {
  let voice: Int
  let instrument: Int
  let lowest: Int
  let notes: [[Int]]
  let ends_at: Int?
  let level: Int?
  let swung_starts: [Double]?
  let glide: Bool?
  let glides_from: [Int?]?
}

private struct VectorDrums: Decodable {
  let bars: Int
  let pattern_steps: Int
  let patterns: [[String: [Int]]]
  let soft: [[String: [Int]]]
  let order: String
  let hits: [[Int]]
  let level: Int?
}

private extension Data {
  init?(hexString: String) {
    let clean = hexString.replacingOccurrences(of: " ", with: "")
    guard clean.count.isMultiple(of: 2) else { return nil }
    var data = Data(capacity: clean.count / 2)
    var index = clean.startIndex
    while index < clean.endIndex {
      let next = clean.index(index, offsetBy: 2)
      guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
      data.append(byte)
      index = next
    }
    self = data
  }
}
