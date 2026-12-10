import Foundation
@testable import MC1Services
import Testing

@Suite("Radio timezone")
@MainActor
struct RadioTimezoneTests {
  @Test
  func `whole-hour offset calculation keeps whole hours inside the radio range`() {
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: 0, allowFractional: false) == 0)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: -25200, allowFractional: false) == -28)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: 50400, allowFractional: false) == 56)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: -43200, allowFractional: false) == -48)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: 19800, allowFractional: false) == nil)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: 20700, allowFractional: false) == nil)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: 46800, allowFractional: false) == 52)
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: -46800, allowFractional: false) == nil)
  }

  @Test(arguments: [
    (0, "0"),
    (-25200, "-7"),
    (-43200, "-12"),
    (50400, "14"),
    (19800, "5.5"),
    (20700, "5.75"),
    (-12600, "-3.5"),
    (45900, "12.75"),
    (49500, "13.75"),
    (-900, "-0.25"),
    (-1800, "-0.5"),
    (-2700, "-0.75"),
  ])
  func `fractional offset calculation formats quarter-hour values in range`(
    secondsFromGMT: Int,
    expectedCLIValue: String
  ) {
    let quarterHours = RadioTimezone.offsetQuarterHours(secondsFromGMT: secondsFromGMT, allowFractional: true)
    #expect(quarterHours != nil)
    if let quarterHours {
      #expect(RadioTimezone.cliValue(forQuarterHours: quarterHours) == expectedCLIValue)
    }
  }

  @Test(arguments: [-44100, 51300, 1200, -600])
  func `fractional offset calculation rejects out-of-range and sub-quarter offsets`(secondsFromGMT: Int) {
    #expect(RadioTimezone.offsetQuarterHours(secondsFromGMT: secondsFromGMT, allowFractional: true) == nil)
  }

  @Test
  func `sync writes when the stored offset differs`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("> 0")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: false,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset", "set tz.offset -7"])
  }

  @Test
  func `sync skips the write when the radio already matches`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("> -7")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: false,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset"])
  }

  @Test(arguments: [19800, 20700])
  func `sync sends nothing for a fractional offset when firmware lacks fractional support`(secondsFromGMT: Int) async {
    let mock = MockConfigurationSession()
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: false,
      secondsFromGMT: secondsFromGMT,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls.isEmpty)
  }

  @Test(arguments: [
    ("> 0.0", 19800, "5.5"),
    ("> 5.0", 20700, "5.75"),
    ("> -3.0", -12600, "-3.5"),
  ])
  func `sync writes fractional offset when supported and radio differs`(
    reply: String,
    secondsFromGMT: Int,
    expectedValue: String
  ) async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply(reply)
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: true,
      secondsFromGMT: secondsFromGMT,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset", "set tz.offset \(expectedValue)"])
  }

  @Test
  func `sync sends nothing when the radio has no radio CLI`() async {
    let mock = MockConfigurationSession()
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: false,
      supportsFractionalOffset: false,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls.isEmpty)
  }

  @Test
  func `sync returns after an error reply without writing`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("Error: bad offset")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: false,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset"])
  }

  @Test
  func `sync skips the write when the connection changed during the read`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("> 0")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: false,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { false }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset"])
  }

  @Test(arguments: [
    ("> -7.0", -25200),
    ("> 0.0", 0),
    ("> -0.0", 0),
    (">  -7.0 ", -25200),
    ("> 5.5", 19800),
    ("> 5.50", 19800),
    ("> 5.75", 20700),
    ("> -3.5", -12600),
  ])
  func `sync skips the write when a float reply already matches`(reply: String, secondsFromGMT: Int) async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply(reply)
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: true,
      secondsFromGMT: secondsFromGMT,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset"])
  }

  @Test
  func `sync writes when a fractional radio offset differs from a whole hour phone offset`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("> 5.5")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: true,
      secondsFromGMT: 18000,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset", "set tz.offset 5"])
  }

  @Test(arguments: ["> nan", "> inf", "> ", "> abc"])
  func `sync overwrites non-finite, empty, or malformed replies`(reply: String) async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply(reply)
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: true,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset", "set tz.offset -7"])
  }

  @Test
  func `sync skips the write when the radio does not support tz.offset`() async {
    let mock = MockConfigurationSession()
    await mock.setCLIReply("Unknown command")
    let settings = SettingsService(session: mock)

    await RadioTimezone.syncIfNeeded(
      supportsRadioCLI: true,
      supportsFractionalOffset: true,
      secondsFromGMT: -25200,
      settings: settings,
      stillCurrent: { true }
    )

    #expect(await mock.runCliCommandCalls == ["get tz.offset"])
  }
}
