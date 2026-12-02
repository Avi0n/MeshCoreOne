import Foundation
import os

/// Re-validates redirect destinations so link and image requests cannot
/// follow an initially safe URL to a private host.
final class RedirectSafetyDelegate: NSObject, URLSessionTaskDelegate {
  private static let maxRedirects = 5

  private let upgradeToHTTPS: Bool
  private let redirectCounts = OSAllocatedUnfairLock<[ObjectIdentifier: Int]>(initialState: [:])

  init(upgradeToHTTPS: Bool = true) {
    self.upgradeToHTTPS = upgradeToHTTPS
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let taskKey = ObjectIdentifier(task)
    let redirectCount = redirectCounts.withLock { counts -> Int in
      let next = (counts[taskKey] ?? 0) + 1
      counts[taskKey] = next
      return next
    }
    guard redirectCount <= Self.maxRedirects else {
      completionHandler(nil)
      return
    }

    guard let hop = request.url else {
      completionHandler(nil)
      return
    }
    let destination = upgradeToHTTPS ? LinkPreviewService.httpsScrapeURL(for: hop) : hop
    // Following the URL that just responded would repeat the response.
    if let responded = response.url?.absoluteString, destination.absoluteString == responded {
      completionHandler(nil)
      return
    }
    Task {
      let isSafe = await URLSafetyChecker.isSafe(destination)
      guard isSafe else {
        completionHandler(nil)
        return
      }
      var followed = request
      followed.url = destination
      completionHandler(followed)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    let taskKey = ObjectIdentifier(task)
    redirectCounts.withLock { counts in
      counts[taskKey] = nil
    }
  }
}
