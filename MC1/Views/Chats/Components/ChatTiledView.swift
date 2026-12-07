import MessagingUI
import SwiftUI

/// MessagingUI.TiledView provides stable prepend positioning and controlled append-follow for chat.
struct ChatTiledView<Item: Identifiable & Hashable & Sendable, Content: View>: View where Item.ID == UUID {
  let items: [Item]
  let cellContent: (Item) -> Content

  /// Themed canvas color; `nil` leaves the background transparent so the
  /// surrounding surface shows through.
  var contentBackground: Color?

  @Binding var isAtBottom: Bool
  @Binding var unreadCount: Int

  /// Bumped by callers to pin the visual bottom. Honored only while `isAtBottom`
  /// is already true; `ScrollToBottomButton` calls `scrollPosition.scrollTo` itself.
  var scrollToBottomRequest: Int = 0

  /// Request an unconditional bottom scroll, including while reading history.
  var userScrollToBottomRequest: Int = 0

  /// Returns whether an appended row raises the unread badge while scrolled up.
  var countsTowardUnread: (Item) -> Bool = { _ in true }

  /// Bumped by callers to jump to `scrollTargetID` (mention / reply / deeplink / divider).
  var scrollToTargetRequest: Int = 0
  var scrollTargetID: Item.ID?

  /// Stops append and replace from jumping to the newest row, so a search hit stays put.
  var suppressAutoScrollOnAppend: Bool = false

  /// One-shot item the list opens scrolled to on the first non-empty snapshot;
  /// nil opens at the bottom. Drives the library's initial scroll target.
  var initialScrollTargetID: Item.ID?

  /// Invoked when the top is reached, to page in older messages.
  var onLoadOlder: (@MainActor @Sendable () async -> Void)?

  /// Whether newer messages exist below the loaded historical window.
  var hasNewerMessages: Bool = false

  /// Invoked when the bottom of a detached historical window is reached, to page in newer messages.
  var onLoadNewer: (@MainActor @Sendable () async -> Void)?

  /// Invoked when tapping the scroll-to-bottom button while detached from the live tail.
  var onJumpToLatest: (@MainActor @Sendable () async -> Bool)?

  /// Retire the opening target after its first positioned geometry report so a later rebuild cannot replay it.
  var onInitialTargetConsumed: (() -> Void)?

  /// Message heights kept across views, so a reopen skips measuring
  /// unchanged items. Nil measures on each open.
  var sizeCache: TiledSizeCache<ChatTiledEntry<Item>>?

  var accessibilityHeadingIDs: [UUID]
  var retentionNoticeDays: Int?

  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.appTheme) private var appTheme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var scrollPosition: TiledScrollPosition
  @State private var host = CellContentHost<Item, Content>()
  @State private var newestID: Item.ID?
  @State private var hasConsumedInitialGeometry = false
  @State private var jumpToLatestTask: Task<Void, Never>?

  private var openingScrollTargetID: Item.ID? {
    guard !hasConsumedInitialGeometry else { return nil }
    return scrollTargetID ?? initialScrollTargetID
  }

  init(
    items: [Item],
    cellContent: @escaping (Item) -> Content,
    contentBackground: Color? = nil,
    isAtBottom: Binding<Bool>,
    unreadCount: Binding<Int>,
    scrollToBottomRequest: Int = 0,
    userScrollToBottomRequest: Int = 0,
    countsTowardUnread: @escaping (Item) -> Bool = { _ in true },
    scrollToTargetRequest: Int = 0,
    scrollTargetID: Item.ID? = nil,
    suppressAutoScrollOnAppend: Bool = false,
    initialScrollTargetID: Item.ID? = nil,
    onLoadOlder: (@MainActor @Sendable () async -> Void)? = nil,
    hasNewerMessages: Bool = false,
    onLoadNewer: (@MainActor @Sendable () async -> Void)? = nil,
    onJumpToLatest: (@MainActor @Sendable () async -> Bool)? = nil,
    onInitialTargetConsumed: (() -> Void)? = nil,
    sizeCache: TiledSizeCache<ChatTiledEntry<Item>>? = nil,
    accessibilityHeadingIDs: [UUID] = [],
    retentionNoticeDays: Int? = nil
  ) {
    self.items = items
    self.cellContent = cellContent
    self.contentBackground = contentBackground
    _isAtBottom = isAtBottom
    _unreadCount = unreadCount
    self.scrollToBottomRequest = scrollToBottomRequest
    self.userScrollToBottomRequest = userScrollToBottomRequest
    self.countsTowardUnread = countsTowardUnread
    self.scrollToTargetRequest = scrollToTargetRequest
    self.scrollTargetID = scrollTargetID
    self.suppressAutoScrollOnAppend = suppressAutoScrollOnAppend
    self.initialScrollTargetID = initialScrollTargetID
    self.onLoadOlder = onLoadOlder
    self.hasNewerMessages = hasNewerMessages
    self.onLoadNewer = onLoadNewer
    self.onJumpToLatest = onJumpToLatest
    self.onInitialTargetConsumed = onInitialTargetConsumed
    self.sizeCache = sizeCache
    self.accessibilityHeadingIDs = accessibilityHeadingIDs
    self.retentionNoticeDays = retentionNoticeDays
    // Defer append-follow while an initial target is positioning so incoming messages cannot displace it.
    _scrollPosition = State(initialValue: TiledScrollPosition(
      autoScrollsToBottomOnAppend: !suppressAutoScrollOnAppend && !hasNewerMessages && scrollTargetID == nil && initialScrollTargetID == nil,
      scrollsToBottomOnReplace: !suppressAutoScrollOnAppend && !hasNewerMessages
    ))
  }

  var body: some View {
    host.content = cellContent
    // Cached heights are only valid for the appearance they were measured in.
    sizeCache?.context = appearanceIdentity
    let displayEntries = host.displayEntries(for: items, retentionNoticeDays: retentionNoticeDays)

    return TiledView(items: displayEntries, scrollPosition: $scrollPosition) { entry in
      ChatTiledCell(item: entry, host: host)
    }
    .accessibilityItemIdentifier { id in
      if id == ChatTiledEntry<Item>.retentionNoticeID {
        return ChatScrollConstants.retentionNoticeAccessibilityIdentifier
      }
      return ChatScrollConstants.messageAccessibilityIdentifier(id)
    }
    .accessibilityHeadings(accessibilityHeadingIDs) {
      scrollPosition.cancel()
      scrollPosition.autoScrollsToBottomOnAppend = false
    }
    .sizeCache(sizeCache)
    .prependLoader(onLoadOlder.map { load in
      .loader(perform: load) {
        ProgressView().padding(.vertical, 8)
      }
    })
    .appendLoader(hasNewerMessages ? onLoadNewer.map { load in
      .loader(perform: load) {
        ProgressView().padding(.vertical, 8)
      }
    } : nil)
    .initialScrollTarget(
      id: openingScrollTargetID.map { AnyHashable($0) },
      anchor: scrollTargetID != nil ? .center : .top
    )
    .onTiledScrollGeometryChange { geometry in
      let atLiveBottom = !hasNewerMessages && geometry.pointsFromBottom < ChatScrollConstants.bottomDetectionThreshold
      if atLiveBottom != isAtBottom { isAtBottom = atLiveBottom }
      if atLiveBottom, unreadCount != 0 { unreadCount = 0 }
      // Follow appends only while near the live bottom. A one-shot target's first
      // report is the resting position, so consume it instead of arming follow.
      if openingScrollTargetID == nil {
        scrollPosition.autoScrollsToBottomOnAppend = !suppressAutoScrollOnAppend && atLiveBottom
      }
      if !hasConsumedInitialGeometry {
        onInitialTargetConsumed?()
      }
      hasConsumedInitialGeometry = true
    }
    .onDragIntoBottomSafeArea { ChatKeyboardLift.resignFirstResponder() }
    .softVerticalScrollEdgeEffect()
    .background(contentBackground ?? .clear)
    .legacyTimelineClip()
    .id(appearanceIdentity)
    .overlay(alignment: .bottomTrailing) {
      ScrollToBottomButton(
        isVisible: !isAtBottom || hasNewerMessages,
        unreadCount: unreadCount,
        onTap: {
          if hasNewerMessages {
            jumpToLatest()
          } else {
            scrollUserToBottom()
          }
        }
      )
      .padding(.trailing, 16)
      .padding(.bottom, 8)
    }
    .onChange(of: scrollToBottomRequest) {
      guard isAtBottom, !hasNewerMessages else { return }
      scrollPosition.scrollTo(edge: .bottom, animated: false)
    }
    .onChange(of: userScrollToBottomRequest) {
      scrollUserToBottom()
    }
    .onChange(of: suppressAutoScrollOnAppend) { _, suppress in
      scrollPosition.autoScrollsToBottomOnAppend = !suppress && !hasNewerMessages && isAtBottom
      scrollPosition.scrollsToBottomOnReplace = !suppress && !hasNewerMessages
    }
    .onChange(of: hasNewerMessages) { wasDetached, detached in
      if detached {
        isAtBottom = false
      } else if wasDetached {
        newestID = items.last?.id
      }
      scrollPosition.autoScrollsToBottomOnAppend = !suppressAutoScrollOnAppend && !detached && isAtBottom
      scrollPosition.scrollsToBottomOnReplace = !suppressAutoScrollOnAppend && !detached
    }
    .onChange(of: scrollToTargetRequest) {
      guard let id = scrollTargetID else { return }
      scrollPosition.autoScrollsToBottomOnAppend = false
      scrollPosition.scrollTo(id: id, anchor: .center, animated: !reduceMotion)
    }
    .onChange(of: items.last?.id, initial: true) { _, latest in
      defer { newestID = latest }
      guard !hasNewerMessages, !isAtBottom, let previous = newestID,
            let previousIndex = items.firstIndex(where: { $0.id == previous }) else { return }
      let incoming = items.suffix(from: previousIndex + 1).filter(countsTowardUnread).count
      if incoming > 0 { unreadCount += incoming }
    }
    .onDisappear {
      jumpToLatestTask?.cancel()
      jumpToLatestTask = nil
    }
  }

  private func jumpToLatest() {
    guard jumpToLatestTask == nil else { return }
    jumpToLatestTask = Task { @MainActor in
      defer { jumpToLatestTask = nil }
      let didReturn = await onJumpToLatest?() ?? true
      guard !Task.isCancelled, didReturn else { return }
      unreadCount = 0
      scrollUserToBottom()
    }
  }

  /// Jump to the bottom on explicit user requests; scrollToBottomRequest preserves history when away from bottom.
  private func scrollUserToBottom() {
    scrollPosition.scrollTo(
      edge: .bottom,
      animated: !reduceMotion,
      focusBottomAccessibilityElement: voiceOverEnabled
    )
  }

  /// Rebuild on theme or appearance changes because the library does not reconfigure environment-only cell updates.
  private var appearanceIdentity: String {
    let appearance = AppearanceToken.make(
      colorScheme: colorScheme,
      contrast: colorSchemeContrast,
      dynamicTypeSize: dynamicTypeSize
    )
    return "\(appTheme.id)|\(appearance)"
  }
}

private struct LegacyTimelineClip: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content
    } else {
      content.clipped()
    }
  }
}

private extension View {
  func legacyTimelineClip() -> some View {
    modifier(LegacyTimelineClip())
  }
}

private extension TiledView {
  /// Soft keeps the progressive Liquid Glass blur under the conversation title
  /// capsule and the bottom compose / find bar chrome on iOS 26+.
  @ViewBuilder
  consuming func softVerticalScrollEdgeEffect() -> some View {
    if #available(iOS 26.0, *) {
      scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    } else {
      self
    }
  }
}
