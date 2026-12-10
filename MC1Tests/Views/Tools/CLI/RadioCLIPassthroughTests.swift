@testable import MC1
import Testing

@Suite("RadioCLIPassthrough")
struct RadioCLIPassthroughTests {
  @Test
  func `passthrough get cad and set wifi.ssid, not wifi_ssid or _cad`() {
    #expect(RadioCLIPassthrough.shouldSend("get cad"))
    #expect(RadioCLIPassthrough.shouldSend("set cad on"))
    #expect(RadioCLIPassthrough.shouldSend("set wifi.clear"))
    #expect(RadioCLIPassthrough.shouldSend("set wifi.ssid lab"))
    #expect(!RadioCLIPassthrough.shouldSend("set wifi_ssid lab"))
    #expect(!RadioCLIPassthrough.shouldSend("get _cad"))
    #expect(!RadioCLIPassthrough.shouldSend("get name"))
    #expect(!RadioCLIPassthrough.shouldSend("reboot"))
    #expect(!RadioCLIPassthrough.shouldSend("poweroff"))
    #expect(!RadioCLIPassthrough.shouldSend("shutdown"))
    #expect(!RadioCLIPassthrough.shouldSend("logout"))
    #expect(RadioCLIPassthrough.shouldSend("get wifi.pwd"))
    #expect(RadioCLIPassthrough.shouldSend("set wifi.pwd secret"))
    #expect(RadioCLIPassthrough.shouldSend("get af"))
    #expect(RadioCLIPassthrough.shouldSend("get dutycycle"))
    #expect(RadioCLIPassthrough.shouldSend("get radio.rxgain"))
    #expect(RadioCLIPassthrough.shouldSend("get rxdelay"))
    #expect(RadioCLIPassthrough.shouldSend("blarg"))
  }

  @Test
  func `passthrough follows the 1.18.0 get and set split`() {
    #expect(RadioCLIPassthrough.shouldSend("get wifi.status"))
    #expect(!RadioCLIPassthrough.shouldSend("set wifi.status up"))
    #expect(!RadioCLIPassthrough.shouldSend("get wifi.clear"))
    #expect(RadioCLIPassthrough.shouldSend("set pin 123456"))
    #expect(!RadioCLIPassthrough.shouldSend("get pin"))
    #expect(RadioCLIPassthrough.shouldSend("get fan"))
    #expect(RadioCLIPassthrough.shouldSend("set fan.lo 40"))
    #expect(!RadioCLIPassthrough.shouldSend("get fan.lo"))
  }

  @Test
  func `passthrough follows the 1.19.0 companion keys`() {
    #expect(RadioCLIPassthrough.shouldSend("get ble.name"))
    #expect(RadioCLIPassthrough.shouldSend("set ble.name"))
    #expect(RadioCLIPassthrough.shouldSend("set ble.name field unit"))
    #expect(RadioCLIPassthrough.shouldSend("get adc.multiplier"))
    #expect(RadioCLIPassthrough.shouldSend("set adc.multiplier 2.5"))
    #expect(RadioCLIPassthrough.shouldSend("get buzzer"))
    #expect(RadioCLIPassthrough.shouldSend("set buzzer off"))
    for key in [
      "ui.show_clock", "ui.auto_off_delay", "ui.backlight_delay", "ui.backlight_on_keys",
      "ui.backlight_on_msgs", "ui.auto_off_blank", "ui.auto_off_keep_msgs", "ui.max_partial",
      "ui.nd_name", "ui.gps_action",
    ] {
      #expect(RadioCLIPassthrough.shouldSend("get \(key)"))
      #expect(RadioCLIPassthrough.shouldSend("set \(key) 1"))
    }
    #expect(RadioCLIPassthrough.shouldSend("gps"))
    #expect(RadioCLIPassthrough.shouldSend("gps period 300"))
    #expect(RadioCLIPassthrough.shouldSend("gps once -s"))
    #expect(RadioCLIPassthrough.shouldSend("gps guard accept"))
  }
}
