import AppKit
import CryptoKit
import Foundation
import WebKit

private struct Options {
  var playerPath = ""
  var vectorsPath = ""
  var metricsPath = ""
  var outputPath = ""
  var commit = ""
}

private let songNames = [
  "demo: ringtone",
  "demo: special effect",
  "demo: traveler",
  "demo: party line",
  "demo: tiptoe",
  "extension 10: fast arp",
  "extension 8: swing with a pickup"
]

private enum GeneratorError: Error, CustomStringConvertible {
  case usage
  case missingSong(String)
  case badResult
  case webKit(String)

  var description: String {
    switch self {
    case .usage:
      "usage: generate_synth_reference --player <sq1-player.js> --vectors <test-vectors.json> --output <fixture.json> --commit <sha> [--metrics <reference_metrics.js>]"
    case let .missingSong(name):
      "test vectors are missing \(name)"
    case .badResult:
      "WebKit did not return a JSON string"
    case let .webKit(message):
      message
    }
  }
}

@MainActor
private final class ReferencePage: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  private var webView: WKWebView?
  private var window: NSWindow?
  var onLog: (String) -> Void = { _ in }
  var onResult: (Result<String, Error>) -> Void = { _ in }

  func load(html: String) {
    let content = WKUserContentController()
    content.add(self, name: "log")
    let configuration = WKWebViewConfiguration()
    configuration.userContentController = content
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
    view.navigationDelegate = self
    let host = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    host.contentView = view
    host.setFrame(NSRect(x: -2000, y: -2000, width: 320, height: 240), display: false)
    host.orderFrontRegardless()
    webView = view
    window = host
    view.loadHTMLString(html, baseURL: nil)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    webView.callAsyncJavaScript(
      "return await renderReference()",
      arguments: [:],
      in: nil,
      in: .page
    ) { [weak self] result in
      DispatchQueue.main.async {
        switch result {
        case let .success(value):
          if let json = value as? String {
            self?.onResult(.success(json))
          } else {
            self?.onResult(.failure(GeneratorError.badResult))
          }
        case let .failure(error):
          self?.onResult(.failure(error))
        }
      }
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    DispatchQueue.main.async { [weak self] in
      self?.onResult(.failure(error))
    }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    DispatchQueue.main.async { [weak self] in
      self?.onResult(.failure(error))
    }
  }

  nonisolated func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    let text = MainActor.assumeIsolated { String(describing: message.body) }
    DispatchQueue.main.async { [weak self] in
      self?.onLog(text)
    }
  }
}

private func fail(_ error: Error) -> Never {
  fputs("\(error)\n", stderr)
  exit(1)
}

private func parseOptions() -> Options {
  var options = Options()
  options.metricsPath = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent()
    .appendingPathComponent("reference_metrics.js")
    .path
  var index = 1
  let arguments = CommandLine.arguments
  while index < arguments.count {
    let flag = arguments[index]
    index += 1
    guard index < arguments.count else { fail(GeneratorError.usage) }
    let value = arguments[index]
    index += 1
    switch flag {
    case "--player":
      options.playerPath = value
    case "--vectors":
      options.vectorsPath = value
    case "--metrics":
      options.metricsPath = value
    case "--output":
      options.outputPath = value
    case "--commit":
      options.commit = value
    default:
      fail(GeneratorError.usage)
    }
  }
  if options.playerPath.isEmpty || options.vectorsPath.isEmpty || options.outputPath.isEmpty || options.commit.isEmpty {
    fail(GeneratorError.usage)
  }
  return options
}

private func sha256Hex(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func songPayloads(from vectors: Data) throws -> [[String: String]] {
  let root = try JSONSerialization.jsonObject(with: vectors) as? [String: Any]
  let rows = root?["vectors"] as? [[String: Any]] ?? []
  var byName: [String: String] = [:]
  for row in rows {
    guard let name = row["name"] as? String, let text = row["text"] as? String else { continue }
    byName[name] = text
  }
  return try songNames.map { name in
    guard let text = byName[name] else { throw GeneratorError.missingSong(name) }
    return ["name": name, "text": text]
  }
}

private func pageHTML(player: String, metrics: String, songs: [[String: String]]) throws -> String {
  let songsJSON = try JSONSerialization.data(withJSONObject: songs)
  let songsText = String(decoding: songsJSON, as: UTF8.self)
  let safePlayer = player.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
  let safeMetrics = metrics.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
  return """
  <!DOCTYPE html>
  <meta charset="utf-8">
  <script>
  console.log = (...parts) => window.webkit.messageHandlers.log.postMessage(parts.join(" "));
  console.error = console.log;
  \(safePlayer)
  const SONGS = \(songsText);
  \(safeMetrics)
  </script>
  """
}

private func writeFixture(json: String, options: Options, playerSHA256: String) throws {
  let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
  guard var root = object as? [String: Any] else { throw GeneratorError.badResult }
  root["commit"] = options.commit
  root["playerSHA256"] = playerSHA256
  let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
  try data.write(to: URL(fileURLWithPath: options.outputPath), options: .atomic)
}

@MainActor
private func run(_ options: Options) {
  let playerURL = URL(fileURLWithPath: options.playerPath)
  let metricsURL = URL(fileURLWithPath: options.metricsPath)
  do {
    let player = try String(contentsOf: playerURL, encoding: .utf8)
    let metrics = try String(contentsOf: metricsURL, encoding: .utf8)
    let songs = try songPayloads(from: Data(contentsOf: URL(fileURLWithPath: options.vectorsPath)))
    let html = try pageHTML(player: player, metrics: metrics, songs: songs)
    let playerSHA256 = sha256Hex(try Data(contentsOf: playerURL))
    let page = ReferencePage()
    page.onLog = { fputs("\($0)\n", stderr) }
    page.onResult = { result in
      switch result {
      case let .success(json):
        do {
          try writeFixture(json: json, options: options, playerSHA256: playerSHA256)
          fputs("wrote \(options.outputPath)\n", stderr)
          NSApp.stop(nil)
          exit(0)
        } catch {
          fail(error)
        }
      case let .failure(error):
        fail(error)
      }
    }
    page.load(html: html)
    DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
      fail(GeneratorError.webKit("timed out waiting for WebKit"))
    }
  } catch {
    fail(error)
  }
}

@main
private struct GeneratorMain {
  static func main() {
    let options = parseOptions()
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        run(options)
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 200) {
      fputs("timed out before WebKit finished\n", stderr)
      exit(1)
    }
    application.run()
  }
}
