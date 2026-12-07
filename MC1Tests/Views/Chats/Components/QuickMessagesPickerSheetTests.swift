import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@Suite("QuickMessagesPickerSheetTests")
struct QuickMessagesPickerSheetTests {
  @Test
  func `showsSearch enables search bar starting at six items`() {
    #expect(!QuickMessagesPickerSheet.showsSearch(itemCount: 0))
    #expect(!QuickMessagesPickerSheet.showsSearch(itemCount: 5))
    #expect(QuickMessagesPickerSheet.showsSearch(itemCount: 6))
  }

  @Test
  func `buildItems resolves standalone templates, preserves unavailable items, and filteredItems matches both`() {
    let fixedDate = Date(timeIntervalSince1970: 1_765_069_800)
    let context = QuickReplyContext.standalone(
      hasConnectedRadio: false,
      batteryPercent: nil,
      region: nil,
      now: fixedDate,
      timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt
    )
    let templates = [
      QuickReplyTemplate(kind: .quickMessage, segments: [.text("test "), .token(.utc)]),
      QuickReplyTemplate(kind: .quickMessage, segments: [.text("Net check battery "), .token(.battery)]),
      QuickReplyTemplate(kind: .quickMessage, segments: [.text("   ")])
    ]

    let items = QuickMessagesPickerSheet.buildItems(templates: templates, context: context, format: .default)
    #expect(items.count == 2)
    #expect(items[0].resolution == .resolved("test 01:10Z"))
    #expect(items[1].resolution == .unavailable(.battery))

    #expect(QuickMessagesPickerSheet.filteredItems(items, query: "").count == 2)
    #expect(QuickMessagesPickerSheet.filteredItems(items, query: "   ").count == 2)
    #expect(QuickMessagesPickerSheet.filteredItems(items, query: "01:10Z").map(\.id) == [items[0].id])
    #expect(QuickMessagesPickerSheet.filteredItems(items, query: "NET").map(\.id) == [items[1].id])
    #expect(QuickMessagesPickerSheet.filteredItems(items, query: "missing").isEmpty)
  }
}
