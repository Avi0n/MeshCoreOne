import Foundation
@testable import MC1Services
import Testing

@Suite("Log redaction")
struct LogRedactionTests {
  @Test
  func `set wifi pwd redacts the value`() {
    let redacted = LogRedaction.cliCommand("set wifi.pwd hunter2")
    #expect(redacted == "set wifi.pwd [REDACTED]")
    #expect(!redacted.contains("hunter2"))
  }

  @Test
  func `set pin redacts the value`() {
    let redacted = LogRedaction.cliCommand("set pin 123456")
    #expect(redacted == "set pin [REDACTED]")
    #expect(!redacted.contains("123456"))
  }

  @Test
  func `set guest password redacts single and multi word values`() {
    let single = LogRedaction.cliCommand("set guest.password openSesame")
    #expect(single == "set guest.password [REDACTED]")
    #expect(!single.contains("openSesame"))

    let multi = LogRedaction.cliCommand("set guest.password correct horse battery")
    #expect(multi == "set guest.password [REDACTED]")
    #expect(!multi.contains("correct"))
    #expect(!multi.contains("battery"))
  }

  @Test
  func `password and set password redact multi word values`() {
    let bare = LogRedaction.cliCommand("password first second")
    #expect(bare == "password [REDACTED]")
    #expect(!bare.contains("first"))
    #expect(!bare.contains("second"))

    let viaSet = LogRedaction.cliCommand("set password first second")
    #expect(viaSet == "set password [REDACTED]")
    #expect(!viaSet.contains("first"))
    #expect(!viaSet.contains("second"))
  }

  @Test
  func `set bridge secret and prv key redact their values`() {
    let bridge = LogRedaction.cliCommand("set bridge.secret myBridgeSecret")
    #expect(bridge == "set bridge.secret [REDACTED]")
    #expect(!bridge.contains("myBridgeSecret"))

    let key = String(repeating: "ab", count: 64)
    let prvKey = LogRedaction.cliCommand("set prv.key \(key)")
    #expect(prvKey == "set prv.key [REDACTED]")
    #expect(!prvKey.contains(key))
  }

  @Test
  func `leading whitespace and tabs still trigger sensitive command redaction`() {
    let pin = LogRedaction.cliCommand("  \tset pin 123456")
    #expect(pin == "set pin [REDACTED]")
    #expect(!pin.contains("123456"))

    let wifi = LogRedaction.cliCommand("  set wifi.pwd secret")
    #expect(wifi == "set wifi.pwd [REDACTED]")
    #expect(!wifi.contains("secret"))

    let tabSeparated = LogRedaction.cliCommand("set guest.password\tsecret")
    #expect(tabSeparated == "set guest.password [REDACTED]")
    #expect(!tabSeparated.contains("secret"))
  }

  @Test
  func `get wifi pwd and non-secret set commands are unchanged`() {
    #expect(LogRedaction.cliCommand("get wifi.pwd") == "get wifi.pwd")
    #expect(LogRedaction.cliCommand("get guest.password") == "get guest.password")
    #expect(LogRedaction.cliCommand("set name RepeaterOne") == "set name RepeaterOne")
  }

  @Test
  func `set ro password redacts single and multi word values`() {
    let single = LogRedaction.cliCommand("set ro.password openSesame")
    #expect(single == "set ro.password [REDACTED]")
    #expect(!single.contains("openSesame"))

    let multi = LogRedaction.cliCommand("set ro.password correct horse battery")
    #expect(multi == "set ro.password [REDACTED]")
    #expect(!multi.contains("correct"))
    #expect(!multi.contains("battery"))

    let mixedCase = LogRedaction.cliCommand("SET RO.PASSWORD secret")
    #expect(mixedCase == "SET RO.PASSWORD [REDACTED]")
    #expect(!mixedCase.contains("secret"))
  }

  @Test
  func `bare set ro password and get ro password stay unredacted`() {
    #expect(LogRedaction.cliCommand("set ro.password") == "set ro.password")
    #expect(LogRedaction.cliCommand("  set ro.password   ") == "  set ro.password   ")
    #expect(LogRedaction.cliCommand("get ro.password") == "get ro.password")
  }
}
