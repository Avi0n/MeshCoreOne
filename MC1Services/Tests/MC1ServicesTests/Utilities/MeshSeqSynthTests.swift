import Foundation
@testable import MC1Services
import Testing

@Suite("MeshSeq DSP Synthesizer Tests")
struct MeshSeqSynthTests {
  @Test
  func `ringtone demo renders finite non-silent audio within clipping ceiling`() throws {
    let song = try MeshSeqCodec.decodeSong(from: "sq1:#fKAyc7W0pXd1Em&+\"uJPY\"")
    let plan = MeshSeqRenderPlan(song: song)
    #expect(plan.isPlayable == true)

    let headroom = plan.estimateHeadroomGain()
    #expect(headroom > 0 && headroom <= 1.0)

    var stream = MeshSeqSynthStream(plan: plan, loop: false, trimGain: headroom)
    var chunkCount = 0
    var maxAbs: Float = 0
    var sumSquares: Double = 0

    while let chunk = stream.renderNextChunk(frameCount: 44100) {
      chunkCount += 1
      for sample in chunk {
        #expect(sample.isFinite)
        let mag = abs(sample)
        if mag > maxAbs { maxAbs = mag }
        sumSquares += Double(sample) * Double(sample)
      }
      if chunkCount > 20 { break }
    }

    #expect(chunkCount > 0)
    #expect(sumSquares > 0.01)
    #expect(maxAbs <= 0.9201)
  }

  @Test
  func `all 128 GM instruments and all 8 drums produce finite non-silent samples`() {
    for instrument in 0..<MeshSeqInstrumentTables.instrumentCount {
      let song = MeshSeqSong(
        stepsPerQuarter: 4,
        bpm: 120,
        voices: [
          MeshSeqVoice(
            lowestNote: 60,
            instrument: instrument,
            notes: [MeshSeqNote(startStep: 0, lengthSteps: 4, pitch: 60)]
          )
        ]
      )
      let plan = MeshSeqRenderPlan(song: song)
      var stream = MeshSeqSynthStream(plan: plan, loop: false, trimGain: 1.0)
      let chunk = stream.renderNextChunk(frameCount: 8820) ?? []
      #expect(!chunk.isEmpty, "Instrument \(instrument) produced empty chunk")
      var peak: Float = 0
      for sample in chunk {
        #expect(sample.isFinite, "Instrument \(instrument) produced non-finite sample")
        peak = max(peak, abs(sample))
      }
      #expect(peak > 1e-4, "Instrument \(instrument) was silent")
    }

    for drumSound in 0..<MeshSeqDrumPattern.soundCount {
      var hits = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
      hits[drumSound] = [0]
      let song = MeshSeqSong(
        stepsPerQuarter: 4,
        bpm: 120,
        drums: MeshSeqDrums(
          bars: 1,
          patterns: [MeshSeqDrumPattern(hitsBySound: hits)]
        )
      )
      let plan = MeshSeqRenderPlan(song: song)
      var stream = MeshSeqSynthStream(plan: plan, loop: false, trimGain: 1.0)
      let chunk = stream.renderNextChunk(frameCount: 8820) ?? []
      #expect(!chunk.isEmpty, "Drum \(drumSound) produced empty chunk")
      var peak: Float = 0
      for sample in chunk {
        #expect(sample.isFinite)
        peak = max(peak, abs(sample))
      }
      #expect(peak > 1e-4, "Drum \(drumSound) was silent")
    }
  }

  @Test
  func `chunked streaming matches single pass across chunk and loop boundaries`() {
    let song = MeshSeqSong(
      stepsPerQuarter: 4,
      bpm: 120,
      voices: [
        MeshSeqVoice(
          lowestNote: 48,
          instrument: 102, // Echo Drops exercises echo buffer + tail continuity
          notes: [MeshSeqNote(startStep: 0, lengthSteps: 8, pitch: 60)]
        )
      ]
    )
    let plan = MeshSeqRenderPlan(song: song)
    var oneShotStream = MeshSeqSynthStream(plan: plan, loop: true, trimGain: 0.8)
    let continuous = oneShotStream.renderNextChunk(frameCount: 88200) ?? []

    var chunkedStream = MeshSeqSynthStream(plan: plan, loop: true, trimGain: 0.8)
    let partA = chunkedStream.renderNextChunk(frameCount: 44100) ?? []
    let partB = chunkedStream.renderNextChunk(frameCount: 44100) ?? []
    let combined = partA + partB

    #expect(continuous.count == combined.count)
    var maxDiff: Float = 0
    for i in 0..<continuous.count {
      maxDiff = max(maxDiff, abs(continuous[i] - combined[i]))
    }
    #expect(maxDiff < 1e-6)
  }

  private struct DrumChunkCase {
    let spq: Int
    let bpm: Int
    let pickup: Int
    let swing: Int
    let hitSteps: [Int]
    let sampleRate: Double
    let chunkFrames: Int
  }

  @Test
  func `chunked drum streaming matches single pass across pickup and high-swing boundaries`() {
    let cases: [DrumChunkCase] = [
      DrumChunkCase(spq: 14, bpm: 81, pickup: 7, swing: 100, hitSteps: [21], sampleRate: 44100, chunkFrames: 44100),
      DrumChunkCase(spq: 14, bpm: 81, pickup: 7, swing: 100, hitSteps: [21], sampleRate: 16000, chunkFrames: 16000),
      DrumChunkCase(
        spq: 14,
        bpm: 81,
        pickup: 7,
        swing: 100,
        hitSteps: [0, 7, 14, 21, 28, 35],
        sampleRate: 44100,
        chunkFrames: 44100
      ),
      DrumChunkCase(
        spq: 14,
        bpm: 120,
        pickup: 3,
        swing: 90,
        hitSteps: [0, 5, 13, 21, 27, 41],
        sampleRate: 44100,
        chunkFrames: 22050
      ),
      DrumChunkCase(
        spq: 10,
        bpm: 95,
        pickup: 5,
        swing: 100,
        hitSteps: [0, 5, 10, 15, 20, 25],
        sampleRate: 44100,
        chunkFrames: 11025
      ),
      DrumChunkCase(
        spq: 8,
        bpm: 130,
        pickup: 2,
        swing: 100,
        hitSteps: [0, 4, 8, 12, 16, 20],
        sampleRate: 44100,
        chunkFrames: 14700
      ),
      DrumChunkCase(
        spq: 4,
        bpm: 120,
        pickup: 1,
        swing: 85,
        hitSteps: [0, 2, 4, 6, 8, 10],
        sampleRate: 44100,
        chunkFrames: 8820
      )
    ]

    for testCase in cases {
      var hits = Array(repeating: [Int](), count: MeshSeqDrumPattern.soundCount)
      hits[0] = testCase.hitSteps
      hits[1] = testCase.hitSteps.filter { $0 > 0 }
      let song = MeshSeqSong(
        stepsPerQuarter: testCase.spq,
        bpm: testCase.bpm,
        pickupSteps: testCase.pickup,
        swingAmount: testCase.swing,
        drums: MeshSeqDrums(
          bars: 2,
          patterns: [MeshSeqDrumPattern(hitsBySound: hits)]
        )
      )
      let plan = MeshSeqRenderPlan(song: song)
      let totalFrames = testCase.chunkFrames * 3

      var oneShot = MeshSeqSynthStream(plan: plan, sampleRate: testCase.sampleRate, loop: true, trimGain: 1.0)
      let continuous = oneShot.renderNextChunk(frameCount: totalFrames) ?? []

      var chunked = MeshSeqSynthStream(plan: plan, sampleRate: testCase.sampleRate, loop: true, trimGain: 1.0)
      var combined: [Float] = []
      combined.reserveCapacity(totalFrames)
      var firstChunkPeak: Float = 0
      for chunkIndex in 0..<3 {
        let chunk = chunked.renderNextChunk(frameCount: testCase.chunkFrames) ?? []
        if chunkIndex == 0 {
          firstChunkPeak = chunk.reduce(Float(0)) { max($0, abs($1)) }
        }
        combined.append(contentsOf: chunk)
      }

      #expect(continuous.count == totalFrames)
      #expect(combined == continuous, "Chunked drum render diverged for spq=\(testCase.spq) pickup=\(testCase.pickup)")
      #expect(firstChunkPeak > 1e-4, "First chunk missed expected drum onset for spq=\(testCase.spq)")
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func `dense 10-voice and 8-drum fast sequence stays within polyphony cap`() {
    var voices: [MeshSeqVoice] = []
    for v in 0..<MeshSeqSong.maxVoices {
      let notes = (0..<64).map { step in
        MeshSeqNote(startStep: step, lengthSteps: 8, pitch: 48 + (v * 3 + step) % 24)
      }
      voices.append(MeshSeqVoice(lowestNote: 48, instrument: v * 11, notes: notes))
    }
    let fullPattern = Array(0..<64)
    let drums = MeshSeqDrums(
      bars: 1,
      patterns: [MeshSeqDrumPattern(hitsBySound: Array(repeating: fullPattern, count: MeshSeqDrumPattern.soundCount))]
    )
    let song = MeshSeqSong(stepsPerQuarter: 15, bpm: 295, voices: voices, drums: drums)
    let plan = MeshSeqRenderPlan(song: song)
    let headroom = plan.estimateHeadroomGain()
    #expect(headroom < 1.0 && headroom > 0.0)

    var stream = MeshSeqSynthStream(plan: plan, loop: true, trimGain: headroom)
    let chunk = stream.renderNextChunk(frameCount: 44100) ?? []

    #expect(chunk.count == 44100)
    #expect(stream.activeVoiceCount <= MeshSeqSynthConstants.maxActiveVoices)
    #expect(stream.activeDrumCount <= MeshSeqSynthConstants.maxActiveDrums)
    #expect(chunk.allSatisfy { $0.isFinite && abs($0) <= 0.9201 })
  }

  @Test
  func `zero-duration song returns nil without NaN or hang`() {
    let song = MeshSeqSong(stepsPerQuarter: 4, bpm: 120)
    let plan = MeshSeqRenderPlan(song: song)
    #expect(plan.isPlayable == false)
    #expect(plan.estimateHeadroomGain() == 1.0)

    var stream = MeshSeqSynthStream(plan: plan)
    #expect(stream.isFinished == true)
    #expect(stream.renderNextChunk(frameCount: 44100) == nil)
  }

  @Test
  func `extension 10 fast arp collapses group to held segments, suppresses glide, and renders distinct audio`() throws {
    let song = try MeshSeqCodec.decodeSong(
      from: "sq1:*t#BM5X/?*YhdzTc*TsaYJu_itcEuC?B=O,+<VPB{t!#)@^K#FVBDH9FvD"
    )
    var glideSong = song
    for index in 1...3 {
      glideSong.voices[index].glide = true
    }

    let plan = MeshSeqRenderPlan(song: glideSong)
    let voice1Count = song.voices[0].notes.count
    #expect(plan.notes.count == voice1Count + 6)
    let arpNotes = plan.notes.filter { $0.fastArp != nil }
    #expect(arpNotes.count == 6)
    #expect(arpNotes.allSatisfy { $0.fromPitch == nil && $0.fastArp?.stepSeconds == 0.02 })

    var fastStream = MeshSeqSynthStream(plan: MeshSeqRenderPlan(song: song), loop: false, trimGain: 1.0)
    let fastChunk = fastStream.renderNextChunk(frameCount: 22050) ?? []
    #expect(fastChunk.count == 22050)
    #expect(fastChunk.contains { abs($0) > 1e-4 })
    #expect(fastChunk.allSatisfy { $0.isFinite && abs($0) <= 0.9201 })

    var chordSong = song
    chordSong.voices[1].fastArpMs = nil
    var chordStream = MeshSeqSynthStream(plan: MeshSeqRenderPlan(song: chordSong), loop: false, trimGain: 1.0)
    let chordChunk = chordStream.renderNextChunk(frameCount: 22050) ?? []
    #expect(fastChunk != chordChunk)

    var pitchedNoiseSong = song
    pitchedNoiseSong.voices[1].instrument = 122
    var noiseStream = MeshSeqSynthStream(plan: MeshSeqRenderPlan(song: pitchedNoiseSong), loop: false, trimGain: 1.0)
    let noiseChunk = noiseStream.renderNextChunk(frameCount: 8820) ?? []
    #expect(noiseChunk.count == 8820)
    #expect(noiseChunk.contains { abs($0) > 1e-4 })
    #expect(noiseChunk.allSatisfy { $0.isFinite && abs($0) <= 0.9201 })
  }
}
