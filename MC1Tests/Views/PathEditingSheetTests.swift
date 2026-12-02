import Foundation
@testable import MC1
@testable import MC1Services
import SwiftUI
import Testing
import UIKit

@Suite("PathEditingSheet", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct PathEditingSheetTests {
  @Test
  func `PathEditingSheet shows ProgressView while isSettingPath for non-empty and empty paths`() throws {
    let defaults = try #require(UserDefaults(suiteName: "test.\(UUID().uuidString)"))
    let vm = PathManagementViewModel(defaults: defaults)
    let hop = PathHop(hashBytes: Data([0x11]), publicKey: nil, resolvedName: "Hop 1")
    vm.editablePath = [hop]
    let contact = ContactDTO.fixture(name: "Node")

    let host = try HostedWindow(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844),
      root: PathEditingSheet(viewModel: vm, contact: contact)
        .environment(\.locale, Locale(identifier: "en_US"))
    )
    defer { host.close() }
    host.layout()
    #expect(!containsActivityIndicator(in: host.window))

    vm.isSettingPath = true
    host.layout()
    #expect(containsActivityIndicator(in: host.window))

    vm.editablePath = []
    host.layout()
    #expect(containsActivityIndicator(in: host.window))

    vm.isSettingPath = false
    host.layout()
    #expect(!containsActivityIndicator(in: host.window))
  }

  private func containsActivityIndicator(in view: UIView) -> Bool {
    if view is UIActivityIndicatorView || view is UIProgressView { return true }
    return view.subviews.contains { containsActivityIndicator(in: $0) }
  }
}
