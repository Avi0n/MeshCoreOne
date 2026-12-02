#if DEBUG
  @testable import MC1
  import MC1Services
  import Testing

  struct WiFiLaunchTargetTests {
    @Test func `parses separate host and port argument`() {
      let target = WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "127.0.0.1:64610"])
      #expect(target == WiFiLaunchTarget(host: "127.0.0.1", port: 64610))
    }

    @Test func `parses equals form host and port`() {
      let target = WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect=localhost:5000"])
      #expect(target == WiFiLaunchTarget(host: "localhost", port: 5000))
    }

    @Test func `defaults port when omitted`() {
      let target = WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "127.0.0.1"])
      #expect(target == WiFiLaunchTarget(host: "127.0.0.1", port: ConnectionMethod.defaultWiFiPort))
    }

    @Test func `returns nil when flag is absent`() {
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "-screenshotMode"]) == nil)
    }

    @Test func `returns nil for missing or invalid host and port`() {
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect"]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect="]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "127.0.0.1:0"]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "127.0.0.1:abc"]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "127.0.0.1:70000"]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", "999.0.0.1:5000"]) == nil)
      #expect(WiFiLaunchTarget.parse(arguments: ["MC1", "--wifi-connect", ":5000"]) == nil)
    }
  }
#endif
