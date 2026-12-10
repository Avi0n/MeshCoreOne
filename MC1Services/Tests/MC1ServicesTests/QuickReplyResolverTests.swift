import Foundation
@testable import MC1Services
import Testing

@Suite("QuickReplies")
struct QuickReplyResolverTests {
  @Test
  func `ack with 1-byte, 2-byte, and 3-byte path hashes resolves across path formats`() {
    let ackTemplate = QuickRepliesPreferences.defaultTemplates[0]

    let oneByteContext = QuickReplyContext(
      senderName: "Alex",
      isFloodRouted: true,
      pathHops: ["2A", "BB", "EE", "CC"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 8.5
    )
    #expect(
      QuickReplyResolver.resolve(ackTemplate, context: oneByteContext, format: .default)
        == "ack, 2A,BB,EE,CC"
    )
    #expect(
      QuickReplyResolver.resolve(
        ackTemplate,
        context: oneByteContext,
        format: QuickReplyPathFormat(separator: .comma, uppercaseHex: false, zeroHopStyle: .direct)
      ) == "ack, 2a,bb,ee,cc"
    )
    #expect(
      QuickReplyResolver.resolve(
        ackTemplate,
        context: oneByteContext,
        format: QuickReplyPathFormat(separator: .arrow, uppercaseHex: true, zeroHopStyle: .direct)
      ) == "ack, 2A → BB → EE → CC"
    )
    #expect(
      QuickReplyResolver.resolve(
        ackTemplate,
        context: oneByteContext,
        format: QuickReplyPathFormat(separator: .space, uppercaseHex: false, zeroHopStyle: .direct)
      ) == "ack, 2a bb ee cc"
    )

    let twoByteContext = QuickReplyContext(
      senderName: "Sam",
      isFloodRouted: true,
      pathHops: ["2A4F", "BB12", "EE09"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 3.2
    )
    #expect(
      QuickReplyResolver.resolve(ackTemplate, context: twoByteContext, format: .default)
        == "ack, 2A4F,BB12,EE09"
    )

    let threeByteContext = QuickReplyContext(
      senderName: "Jordan",
      isFloodRouted: true,
      pathHops: ["2A4F01", "BB1202"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 1.0
    )
    #expect(
      QuickReplyResolver.resolve(ackTemplate, context: threeByteContext, format: .default)
        == "ack, 2A4F01,BB1202"
    )
  }

  @Test
  func `zero-hop flood arrival resolves path and hops and omits first or last hop`() {
    let context = QuickReplyContext(
      senderName: "Jordan",
      isFloodRouted: true,
      pathHops: [],
      isZeroHop: true,
      isPathUnavailable: false,
      snr: 11.4
    )
    let ackPath = QuickRepliesPreferences.defaultTemplates[0]
    let ackSignal = QuickRepliesPreferences.defaultTemplates[1]
    let heardVia = QuickRepliesPreferences.defaultTemplates[2]

    #expect(QuickReplyResolver.resolve(ackPath, context: context, format: .default) == "ack, direct")
    #expect(
      QuickReplyResolver.resolve(
        ackPath,
        context: context,
        format: QuickReplyPathFormat(separator: .comma, uppercaseHex: false, zeroHopStyle: .zeroHop)
      ) == "ack, 0-hop"
    )
    #expect(
      QuickReplyResolver.resolve(ackSignal, context: context, format: .default)
        == "ack. 0 hops, +11.4 dB"
    )
    #expect(QuickReplyResolver.resolve(heardVia, context: context, format: .default) == nil)
  }

  @Test
  func `direct-routed DM never resolves path templates even when pathLength is zero or hops are unconsumed`() {
    let rxDirectZeroLen = QuickReplyContext(
      senderName: "Alice",
      isFloodRouted: false,
      pathHops: [],
      isZeroHop: true,
      isPathUnavailable: false,
      snr: 6.0
    )
    let rxDirectUnconsumedHops = QuickReplyContext(
      senderName: "Alice",
      isFloodRouted: false,
      pathHops: ["AA", "BB"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 6.0
    )

    for context in [rxDirectZeroLen, rxDirectUnconsumedHops] {
      #expect(context.isPathUnavailable)
      #expect(!context.isZeroHop)
      #expect(context.pathHops.isEmpty)
      for template in QuickRepliesPreferences.defaultTemplates where template.requiresPath {
        #expect(QuickReplyResolver.resolve(template, context: context, format: .default) == nil)
      }
    }

    let snrOnly = QuickReplyTemplate(segments: [.text("copy "), .token(.snr)])
    #expect(QuickReplyResolver.resolve(snrOnly, context: rxDirectZeroLen, format: .default) == "copy +6.0 dB")
  }

  @Test
  func `sender and snr resolve uniformly and return nil when missing`() {
    let senderTemplate = QuickReplyTemplate(segments: [.token(.sender), .text(" copy")])
    let validContext = QuickReplyContext(
      senderName: "Alex",
      isFloodRouted: true,
      pathHops: ["2A"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: -4.0
    )
    let missingSenderContext = QuickReplyContext(
      senderName: "   ",
      isFloodRouted: true,
      pathHops: ["2A"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: nil
    )

    #expect(QuickReplyResolver.resolve(senderTemplate, context: validContext, format: .default) == "@[Alex] copy")
    #expect(QuickReplyResolver.resolve(senderTemplate, context: missingSenderContext, format: .default) == nil)

    let ackSignal = QuickRepliesPreferences.defaultTemplates[1]
    #expect(QuickReplyResolver.resolve(ackSignal, context: validContext, format: .default) == "ack. 1 hop, -4.0 dB")
    let twoHopContext = QuickReplyContext(
      senderName: "Alex",
      isFloodRouted: true,
      pathHops: ["2A", "BB"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: -4.0
    )
    #expect(QuickReplyResolver.resolve(ackSignal, context: twoHopContext, format: .default) == "ack. 2 hops, -4.0 dB")
    #expect(QuickReplyResolver.resolve(ackSignal, context: missingSenderContext, format: .default) == nil)
  }

  @Test
  func `text codec round-trips tokens case-insensitively and preserves literal braces`() {
    let original = QuickRepliesPreferences.defaultTemplates[1]
    let formatted = QuickReplyTextCodec.formatForEditor(original.segments)
    #expect(formatted == "ack. {hops}, {snr}")
    #expect(QuickReplyTextCodec.parse(formatted) == original.segments)

    let mixed = QuickReplyTextCodec.parse("hi {PATH} {unknown} {Sender")
    #expect(mixed == [
      .text("hi "),
      .token(.path),
      .text(" {unknown} {Sender")
    ])
  }

  @Test
  func `decoding keeps the previous ack signal template until the app rewrites it`() throws {
    let previousAckSignal = """
    {
      "templates": [
        {
          "id": "A1E0B4C2-1002-4D8E-9A11-000000000002",
          "kind": "messageReply",
          "segments": [
            {"type": "text", "value": "ack "},
            {"type": "token", "value": "path"},
            {"type": "text", "value": " ("},
            {"type": "token", "value": "hops"},
            {"type": "text", "value": ", "},
            {"type": "token", "value": "snr"},
            {"type": "text", "value": ")"}
          ]
        }
      ]
    }
    """
    let decoded = try JSONDecoder().decode(QuickRepliesPreferences.self, from: Data(previousAckSignal.utf8))
    let template = try #require(decoded.templates.first)
    #expect(template.id == UUID(uuidString: "A1E0B4C2-1002-4D8E-9A11-000000000002"))
    #expect(template.segments == [
      .text("ack "),
      .token(.path),
      .text(" ("),
      .token(.hops),
      .text(", "),
      .token(.snr),
      .text(")")
    ])
    let roundTripped = try JSONDecoder().decode(
      QuickRepliesPreferences.self,
      from: JSONEncoder().encode(decoded)
    )
    #expect(roundTripped == decoded)
  }

  @Test
  func `forward-compatible Codable skips unknown token template without losing siblings and preserves empty list`() throws {
    let json = """
    {
      "templates": [
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "segments": [
            {"type": "text", "value": "ack, "},
            {"type": "token", "value": "path"}
          ]
        },
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "segments": [
            {"type": "text", "value": "future "},
            {"type": "token", "value": "futureToken"}
          ]
        },
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "segments": [
            {"type": "futureSegment", "value": "x"}
          ]
        }
      ],
      "pathFormat": {
        "separator": "slash",
        "uppercaseHex": false,
        "zeroHopStyle": "futureZero"
      }
    }
    """
    let decoded = try JSONDecoder().decode(QuickRepliesPreferences.self, from: Data(json.utf8))
    #expect(decoded.templates.count == 1)
    #expect(decoded.templates[0].id == UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
    #expect(decoded.pathFormat.separator == .comma)
    #expect(!decoded.pathFormat.uppercaseHex)
    #expect(decoded.pathFormat.zeroHopStyle == .direct)

    let emptyTemplatesJSON = """
    { "templates": [] }
    """
    let decodedEmpty = try JSONDecoder().decode(QuickRepliesPreferences.self, from: Data(emptyTemplatesJSON.utf8))
    #expect(decodedEmpty.templates.isEmpty)
    #expect(decodedEmpty.pathFormat == .default)
    #expect(decodedEmpty.pathFormat.uppercaseHex)

    let missingTemplatesJSON = "{}"
    let decodedMissing = try JSONDecoder().decode(QuickRepliesPreferences.self, from: Data(missingTemplatesJSON.utf8))
    #expect(decodedMissing.templates == QuickRepliesPreferences.defaultTemplates)
  }

  @Test
  func `explicit template kind persists cleanly, infers legacy JSON, and skips unknown future kind`() throws {
    let plainReply = QuickReplyTemplate(kind: .messageReply, segments: [.text("roger")])
    let encoded = try JSONEncoder().encode(plainReply)
    let roundTripped = try JSONDecoder().decode(QuickReplyTemplate.self, from: encoded)
    #expect(roundTripped.kind == .messageReply)

    let context = QuickReplyContext(
      senderName: "Alice",
      isFloodRouted: false,
      pathHops: [],
      isZeroHop: false,
      isPathUnavailable: true,
      snr: nil
    )
    #expect(QuickReplyResolver.resolve(roundTripped, context: context, format: .default) == "roger")

    let mixedJSON = """
    {
      "templates": [
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "segments": [
            {"type": "text", "value": "ack, "},
            {"type": "token", "value": "path"}
          ]
        },
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "segments": [
            {"type": "text", "value": "ping"}
          ]
        },
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "kind": "messageReply",
          "segments": [
            {"type": "text", "value": "copy"}
          ]
        },
        {
          "id": "44444444-4444-4444-4444-444444444444",
          "kind": "futureKind",
          "segments": [
            {"type": "text", "value": "ignored"}
          ]
        }
      ]
    }
    """
    let decoded = try JSONDecoder().decode(QuickRepliesPreferences.self, from: Data(mixedJSON.utf8))
    #expect(decoded.templates.count == 3)
    #expect(decoded.templates[0].kind == .messageReply)
    #expect(decoded.templates[1].kind == .quickMessage)
    #expect(decoded.templates[2].kind == .messageReply)
  }

  @Test
  func `shared time, radio, and location tokens resolve across locales and time zones`() throws {
    let timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let fixedDate = try #require(calendar.date(from: DateComponents(
      year: 2026,
      month: 12,
      day: 6,
      hour: 17,
      minute: 10
    )))

    let template = QuickReplyTemplate(
      kind: .quickMessage,
      segments: QuickReplyTextCodec.parse(
        "{time} {utc} {date} {battery} {voltage} {region} {grid} {coords} {altitude}",
        allowedTokens: QuickReplyToken.availableTokens(for: .quickMessage)
      )
    )

    let metricContext = QuickReplyContext.standalone(
      hasConnectedRadio: true,
      batteryPercent: 84,
      batteryVoltage: 4.05,
      region: " #us-west ",
      latitude: 37.7749,
      longitude: -122.4194,
      altitudeMeters: 1609.0,
      now: fixedDate,
      timeZone: timeZone,
      locale: Locale(identifier: "de_DE")
    )
    #expect(
      QuickReplyResolver.resolve(template, context: metricContext, format: .default)
        == "17:10 01:10Z 2026-12-06 84% 4.05V #us-west CM87ss 37.774900, -122.419400 1609 m"
    )

    let imperialTemplate = QuickReplyTemplate(kind: .quickMessage, segments: [.token(.altitude)])
    let imperialHigh = QuickReplyContext.standalone(
      altitudeMeters: 1609.0,
      now: fixedDate,
      timeZone: timeZone,
      locale: Locale(identifier: "en_US")
    )
    #expect(QuickReplyResolver.resolve(imperialTemplate, context: imperialHigh, format: .default) == "5279 ft")

    let imperialLow = QuickReplyContext.standalone(
      altitudeMeters: 42.0,
      now: fixedDate,
      timeZone: timeZone,
      locale: Locale(identifier: "en_US")
    )
    #expect(QuickReplyResolver.resolve(imperialTemplate, context: imperialLow, format: .default) == "138 ft")
  }

  @Test
  func `grid token resolves subsquare and returns unavailable for invalid or missing coordinates`() {
    let template = QuickReplyTemplate(kind: .quickMessage, segments: [.token(.grid)])

    let valid = QuickReplyContext.standalone(latitude: 47.6062, longitude: -122.3321)
    #expect(QuickReplyResolver.resolveDetailed(template, context: valid, format: .default) == .resolved("CN87uo"))

    let missing = QuickReplyContext.standalone()
    #expect(QuickReplyResolver.resolveDetailed(template, context: missing, format: .default) == .unavailable(.grid))

    let outOfRange = QuickReplyContext.standalone(latitude: 91.0, longitude: 0.0)
    #expect(QuickReplyResolver.resolveDetailed(template, context: outOfRange, format: .default) == .unavailable(.grid))

    let nonFinite = QuickReplyContext.standalone(latitude: .nan, longitude: .infinity)
    #expect(QuickReplyResolver.resolveDetailed(template, context: nonFinite, format: .default) == .unavailable(.grid))
  }

  @Test
  func `reply-only tokens resolve and hop names fall back to formatted hex or omit without path`() throws {
    let timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let receivedAt = try #require(calendar.date(from: DateComponents(
      year: 2026,
      month: 12,
      day: 6,
      hour: 9,
      minute: 5
    )))

    let template = QuickReplyTemplate(
      kind: .messageReply,
      segments: QuickReplyTextCodec.parse(
        "ack {msgTime} {rssi} x{arrivals} {firstHopName}->{lastHopName}"
      )
    )

    let resolvedContext = QuickReplyContext(
      senderName: "Alex",
      isFloodRouted: true,
      pathHops: ["2a", "bb"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 7.0,
      rssi: -94,
      messageReceivedAt: receivedAt,
      arrivalCount: 3,
      firstHopName: "Ridge",
      lastHopName: nil,
      timeZone: timeZone
    )
    #expect(
      QuickReplyResolver.resolve(template, context: resolvedContext, format: .default)
        == "ack 09:05 -94 dBm x3 Ridge->BB"
    )
    #expect(
      QuickReplyResolver.resolve(
        template,
        context: resolvedContext,
        format: QuickReplyPathFormat(separator: .comma, uppercaseHex: false, zeroHopStyle: .direct)
      ) == "ack 09:05 -94 dBm x3 Ridge->bb"
    )

    let zeroHopContext = QuickReplyContext(
      senderName: "Alex",
      isFloodRouted: true,
      pathHops: [],
      isZeroHop: true,
      isPathUnavailable: false,
      snr: 7.0,
      rssi: -94,
      messageReceivedAt: receivedAt,
      arrivalCount: 1,
      firstHopName: "Ignored",
      lastHopName: "Ignored",
      timeZone: timeZone
    )
    #expect(QuickReplyResolver.resolve(template, context: zeroHopContext, format: .default) == nil)

    let directDMContext = QuickReplyContext(
      senderName: "Alice",
      isFloodRouted: false,
      pathHops: ["2a"],
      isZeroHop: false,
      isPathUnavailable: false,
      snr: 7.0,
      rssi: -80,
      messageReceivedAt: receivedAt,
      arrivalCount: 1,
      firstHopName: "Ignored",
      lastHopName: "Ignored",
      timeZone: timeZone
    )
    #expect(QuickReplyResolver.resolve(template, context: directDMContext, format: .default) == nil)
  }

  @Test
  func `resolveDetailed reports missing tokens and allowedTokens restricts quick-message parsing`() {
    let parsedQuickMessage = QuickReplyTextCodec.parse(
      "{TIME} {batt} {path} {battery}",
      allowedTokens: QuickReplyToken.availableTokens(for: .quickMessage)
    )
    #expect(parsedQuickMessage == [
      .token(.time),
      .text(" {batt} {path} "),
      .token(.battery)
    ])

    let templateFromTokens = QuickReplyTemplate(segments: [.text("Check "), .token(.time)])
    #expect(templateFromTokens.kind == .quickMessage)

    let batteryTemplate = QuickReplyTemplate(kind: .quickMessage, segments: [.text("batt "), .token(.battery)])
    let disconnected = QuickReplyContext.standalone(hasConnectedRadio: false, batteryPercent: nil)
    #expect(
      QuickReplyResolver.resolveDetailed(batteryTemplate, context: disconnected, format: .default)
        == .unavailable(.battery)
    )

    let regionTemplate = QuickReplyTemplate(kind: .quickMessage, segments: [.token(.region)])
    let noRegion = QuickReplyContext.standalone(hasConnectedRadio: true, region: "  ")
    #expect(
      QuickReplyResolver.resolveDetailed(regionTemplate, context: noRegion, format: .default)
        == .unavailable(.region)
    )

    let emptyTemplate = QuickReplyTemplate(kind: .quickMessage, segments: [.text("   ")])
    #expect(
      QuickReplyResolver.resolveDetailed(emptyTemplate, context: disconnected, format: .default)
        == .unavailable(nil)
    )

    let replyTokenInQuickMessage = QuickReplyTemplate(kind: .quickMessage, segments: [.token(.rssi)])
    #expect(
      QuickReplyResolver.resolveDetailed(replyTokenInQuickMessage, context: disconnected, format: .default)
        == .unavailable(.rssi)
    )
  }
}
