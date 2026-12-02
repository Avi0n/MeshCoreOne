import CoreGraphics
import Foundation
@testable import MC1
@testable import MC1Services
import Testing
import UIKit

/// Exercises the synchronous preview seeding in the item-build path. A fresh
/// view model (every open, prewarm, or refresh) must not build link-bearing
/// rows with cold caches: that bakes the preview fragment as a zero-height
/// `EmptyView` whose later restoration to a card visibly reflows the list on
/// every chat open.
@Suite("ChatViewModel preview seeding")
@MainActor
struct ChatViewModelPreviewSeedTests {
  private func makeMessage(text: String) -> MessageDTO {
    MessageDTO(
      id: UUID(),
      radioID: UUID(),
      contactID: nil,
      channelIndex: 0,
      text: text,
      timestamp: 1000,
      createdAt: Date(timeIntervalSince1970: 1000),
      direction: .incoming,
      status: .delivered,
      textType: .plain,
      ackCode: nil,
      pathLength: 0,
      snr: nil,
      senderKeyPrefix: nil,
      senderNodeName: "Sender",
      isRead: false,
      replyToID: nil,
      roundTripTime: nil,
      heardRepeats: 0,
      retryAttempt: 0,
      maxRetryAttempts: 0
    )
  }

  @Test
  func `build inputs detect the message URL synchronously`() {
    let viewModel = ChatViewModel()
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())
    let message = makeMessage(text: "look at https://example.com/article")

    let inputs = viewModel.makeBuildInputs(for: message, previous: nil, next: nil)

    #expect(inputs.cachedURL == URL(string: "https://example.com/article"))
    #expect(viewModel.bake.cachedURLs[message.id] != nil,
            "detection must be recorded so later rebuilds skip the scan")
  }

  @Test
  func `build inputs rehydrate a decoded preview in the same call`() throws {
    let viewModel = ChatViewModel()
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())
    // Unique URL: DecodedPreviewCache is a process singleton shared by tests.
    let urlString = "https://example.com/\(UUID().uuidString)"
    let message = makeMessage(text: "see \(urlString)")
    let url = try #require(URL(string: urlString))

    DecodedPreviewCache.shared.store(
      CachedDecodedPreview(
        dto: LinkPreviewDataDTO(url: urlString, title: "Example", imageWidth: 1200, imageHeight: 630),
        hero: nil,
        icon: nil
      ),
      for: url
    )

    let inputs = viewModel.makeBuildInputs(for: message, previous: nil, next: nil)

    #expect(inputs.previewState == .loaded,
            "a decoded-cache hit must paint .loaded in the same build, skipping the shimmer")
    #expect(viewModel.bake.loadedPreviews[message.id]?.title == "Example")
  }

  @Test
  func `build inputs resolve the remembered hero aspect for the shimmer`() async throws {
    let storeURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("PreviewSeedTests-\(UUID().uuidString).json")
    let dimensionsStore = InlineImageDimensionsStore(fileURL: storeURL)
    defer { try? FileManager.default.removeItem(at: storeURL) }

    let urlString = "https://example.com/\(UUID().uuidString)"
    let url = try #require(URL(string: urlString))
    await dimensionsStore.save(url: url, size: CGSize(width: 1200, height: 630))

    let viewModel = ChatViewModel()
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())
    viewModel.configure(
      dependencies: ChatViewModel.Dependencies(
        dataStore: { nil },
        messageService: { nil },
        notificationService: { nil },
        channelService: { nil },
        roomServerService: { nil },
        contactService: { nil },
        syncCoordinator: { nil },
        connectionState: { .disconnected },
        connectedDevice: { nil },
        currentRadioID: { nil },
        reactionService: { nil },
        chatSendQueueService: { nil },
        inlineImageDimensionsStore: { dimensionsStore },
        prefetchDataStore: { nil }
      ),
      onNavigateToMap: nil,
      linkPreviewCache: nil,
      chatCoordinatorRegistry: nil,
      conversation: nil
    )
    let message = makeMessage(text: "see \(urlString)")

    let inputs = viewModel.makeBuildInputs(for: message, previous: nil, next: nil)

    let aspect = try #require(inputs.previewHeroAspect)
    #expect(abs(aspect - 1200.0 / 630.0) < 0.001,
            "the loading shimmer must reserve the remembered hero footprint")
  }

  @Test
  func `messages without URLs record the negative result and stay fragment-free`() {
    let viewModel = ChatViewModel()
    viewModel.bindCoordinatorForTesting(ChatCoordinator.makeForTesting())
    let message = makeMessage(text: "no links here")

    let inputs = viewModel.makeBuildInputs(for: message, previous: nil, next: nil)

    #expect(inputs.cachedURL == nil)
    // The dictionary is `[UUID: URL?]`, so a stored negative result is the double
    // optional `.some(nil)`: the key is present (outer `.some`) while the detected
    // URL is nil (inner `.none`). Rebuilds key on presence to skip re-scanning.
    #expect(viewModel.bake.cachedURLs[message.id] != nil,
            "the detected-no-URL sentinel must be stored so rebuilds skip re-scanning")
    #expect(viewModel.bake.cachedURLs[message.id] == .some(nil))
  }

  @Test
  func `BubbleResolver resolves cached inline image and preview hero/icon via URL before bake maps hydrate`() throws {
    let viewModel = ChatViewModel()
    let messageID = UUID()
    let imageURL = try #require(URL(string: "https://example.com/\(UUID().uuidString).png"))
    let pageURLString = "https://example.com/\(UUID().uuidString)"
    let pageURL = try #require(URL(string: pageURLString))
    let expectedInline = try #require(UIImage(systemName: "photo"))
    let expectedHero = try #require(UIImage(systemName: "map"))
    let expectedIcon = try #require(UIImage(systemName: "globe"))

    InlineImageCache.shared.storeDecoded(
      CachedDecodedImage(image: expectedInline, isGIF: false, data: nil),
      for: imageURL
    )
    DecodedPreviewCache.shared.store(
      CachedDecodedPreview(
        dto: LinkPreviewDataDTO(url: pageURLString, title: "Title"),
        hero: expectedHero,
        icon: expectedIcon
      ),
      for: pageURL
    )

    let resolver = BubbleResolver(viewModel: viewModel)
    #expect(resolver.image(ImageReference(cacheKey: messageID, role: .inline, url: imageURL)) === expectedInline)
    #expect(resolver.image(ImageReference(cacheKey: messageID, role: .linkPreviewImage, url: pageURL)) === expectedHero)
    #expect(resolver.image(ImageReference(cacheKey: messageID, role: .linkPreviewIcon, url: pageURL)) === expectedIcon)
  }

  @Test
  func `warm item resolves image URL from rendered fragment when cachedURLs is cold`() throws {
    let coordinator = ChatCoordinator.makeForTesting()
    let messageID = UUID()
    let imageURL = try #require(URL(string: "https://example.com/\(UUID().uuidString).png"))
    let message = makeMessage(text: imageURL.absoluteString)
    let item = MessageFragmentBuilder.makeItem(
      for: MessageDTO(
        id: messageID,
        radioID: message.radioID,
        contactID: nil,
        channelIndex: 0,
        text: message.text,
        timestamp: 1000,
        createdAt: Date(timeIntervalSince1970: 1000),
        direction: .incoming,
        status: .delivered,
        textType: .plain,
        ackCode: nil,
        pathLength: 0,
        snr: nil,
        senderKeyPrefix: nil,
        senderNodeName: "Sender",
        isRead: false,
        replyToID: nil,
        roundTripTime: nil,
        heardRepeats: 0,
        retryAttempt: 0,
        maxRetryAttempts: 0
      ),
      inputs: MessageBuildInputs(
        messageID: messageID,
        previewState: .idle,
        loadedPreview: nil,
        cachedURL: imageURL,
        isInlineImageURL: true,
        hasInlineImageRef: false,
        hasPreviewImageRef: false,
        hasPreviewIconRef: false,
        imageIsGIF: false,
        inlineImageAspect: nil,
        previewHeroAspect: nil,
        mapPreviewLatitude: nil,
        mapPreviewLongitude: nil,
        isMapPreviewReady: false,
        formattedText: AttributedString(imageURL.absoluteString),
        baseColor: .incoming,
        formattedPath: nil,
        senderResolution: NodeNameResolution(displayName: "Sender", matchKind: .unresolved),
        showTimestamp: true,
        showDirectionGap: false,
        showSenderName: true,
        showNewMessagesDivider: false,
        showDayDivider: false,
        incomingAvatar: nil,
        translation: nil
      ),
      envInputs: EnvInputs(
        autoPlayGIFs: false,
        showIncomingPath: false,
        showIncomingHopCount: false,
        showIncomingRegion: false,
        showIncomingHeardCount: false,
        showIncomingSendTime: false,
        previewsEnabled: true,
        isHighContrast: false,
        isDark: false,
        mapBasemapIsDark: false,
        showMapPreviews: false,
        isOffline: false,
        currentUserName: "",
        themeID: EnvInputs.defaultThemeID,
        contentSizeCategory: EnvInputs.defaultContentSizeCategory,
        preferredLanguageCode: EnvInputs.defaultPreferredLanguageCode
      )
    )
    let primeOwner = ChatViewModel()
    let writer = coordinator.bindWriter(owner: primeOwner, role: .prime)
    writer?.updateRenderState { $0.with(items: [item], itemIndexByID: [messageID: 0]) }

    let viewModel = ChatViewModel()
    viewModel.attachCoordinator(coordinator)
    var env = EnvInputs.default
    env = EnvInputs(
      autoPlayGIFs: env.autoPlayGIFs,
      showIncomingPath: env.showIncomingPath,
      showIncomingHopCount: env.showIncomingHopCount,
      showIncomingRegion: env.showIncomingRegion,
      showIncomingHeardCount: env.showIncomingHeardCount,
      showIncomingSendTime: env.showIncomingSendTime,
      previewsEnabled: true,
      isHighContrast: env.isHighContrast,
      isDark: env.isDark,
      mapBasemapIsDark: env.mapBasemapIsDark,
      showMapPreviews: env.showMapPreviews,
      isOffline: env.isOffline,
      currentUserName: env.currentUserName,
      themeID: env.themeID,
      contentSizeCategory: env.contentSizeCategory,
      preferredLanguageCode: env.preferredLanguageCode
    )
    viewModel.applyEnvInputs(env)

    #expect(viewModel.bake.cachedURLs[messageID] == nil)
    #expect(viewModel.shouldRequestImageFetch(for: messageID) == true)
  }
}
