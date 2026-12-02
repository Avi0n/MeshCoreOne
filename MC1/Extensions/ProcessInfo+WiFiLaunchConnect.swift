import Foundation
import MC1Services

#if DEBUG
  struct WiFiLaunchTarget: Equatable, Sendable {
    private enum LaunchFlag {
      static let flag = "--wifi-connect"
      static let equalsPrefix = "--wifi-connect="
      static let hostPortSeparator: Character = ":"
    }

    let host: String
    let port: UInt16

    static func parse(arguments: [String]) -> WiFiLaunchTarget? {
      var rawValue: String?
      var index = arguments.startIndex
      while index < arguments.endIndex {
        let arg = arguments[index]
        if arg == LaunchFlag.flag {
          let next = arguments.index(after: index)
          guard next < arguments.endIndex else { return nil }
          rawValue = arguments[next]
          break
        }
        if arg.hasPrefix(LaunchFlag.equalsPrefix) {
          rawValue = String(arg.dropFirst(LaunchFlag.equalsPrefix.count))
          break
        }
        index = arguments.index(after: index)
      }

      guard let rawValue else { return nil }
      let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }

      if let colonIndex = trimmed.lastIndex(of: LaunchFlag.hostPortSeparator) {
        let host = String(trimmed[..<colonIndex])
        let portString = String(trimmed[trimmed.index(after: colonIndex)...])
        guard WiFiAddressFields.isValidHost(host),
              WiFiAddressFields.isValidPort(portString),
              let port = UInt16(portString) else {
          return nil
        }
        return WiFiLaunchTarget(host: host, port: port)
      }

      guard WiFiAddressFields.isValidHost(trimmed) else { return nil }
      return WiFiLaunchTarget(host: trimmed, port: ConnectionMethod.defaultWiFiPort)
    }
  }

  extension ProcessInfo {
    var wifiLaunchTarget: WiFiLaunchTarget? {
      WiFiLaunchTarget.parse(arguments: arguments)
    }
  }
#endif
