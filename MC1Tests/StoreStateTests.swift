@testable import MC1
@testable import MC1Services
import StoreKit
import StoreKitTest
import SwiftUI
import Testing

@MainActor
@Suite("StoreState error mapping")
struct StoreStateErrorMappingTests {
  private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "test.\(UUID().uuidString)")!
  }

  private func makeState(defaults: UserDefaults? = nil) -> StoreState {
    let service = StoreService()
    service.shutdown()
    return StoreState(service: service, defaults: defaults ?? freshDefaults())
  }

  @Test
  func `every StoreServiceError maps to a non-empty localized message`() {
    let state = makeState()
    let cases: [StoreServiceError] = [
      .productsNotLoaded, .productNotFound(productID: "x"),
      .purchaseFailed(reason: "boom"), .verificationFailed,
      .networkUnavailable, .storefrontUnavailable, .unsupported
    ]
    for error in cases {
      #expect(state.localizedMessage(for: error).isEmpty == false)
    }
  }

  @Test
  func `purchaseFailed embeds the underlying reason`() {
    let state = makeState()
    #expect(state.localizedMessage(for: .purchaseFailed(reason: "boom")).contains("boom"))
  }

  @Test
  func `reconcilePendingPurchase is a no-op when there is no pending purchase`() {
    let state = makeState()
    state.reconcilePendingPurchase()
    #expect(state.pendingPurchase == nil)
  }

  @Test
  func `background load failure leaves errorMessage nil until reconcileCatalogLoadError runs`() async {
    let state = makeState()
    await state.service.load(productIDs: ["io.pocketmesh.app.nonexistent"])
    #expect(state.service.loadState == .failed)
    #expect(state.errorMessage == nil)

    state.reconcileCatalogLoadError()
    #expect(state.errorMessage == state.localizedMessage(for: .productsNotLoaded))
  }

  @Test
  func `onConsumablePurchased marks hasTipped and persists across fresh StoreState`() {
    let defaults = freshDefaults()
    let service = StoreService()
    service.shutdown()
    let state = StoreState(service: service, defaults: defaults)
    #expect(!state.hasTipped)
    #expect(!state.hasSupported)

    service.onConsumablePurchased?(StoreCatalog.Theme.bundleAll)
    #expect(!state.hasTipped)

    service.onConsumablePurchased?(StoreCatalog.Tip.coffee)
    #expect(state.hasTipped)
    #expect(state.hasSupported)

    let reloaded = StoreState(service: service, defaults: defaults)
    #expect(reloaded.hasTipped)
    #expect(reloaded.hasSupported)
  }
}

@MainActor
@Suite("StoreState purchase/restore", .serialized, .enabled(if: StoreKitTestAvailability.servesProducts))
final class StoreStatePurchaseTests {
  let session: SKTestSession

  init() throws {
    session = try SKTestSession(configurationFileNamed: "MC1")
    session.disableDialogs = true
    session.askToBuyEnabled = false // reset: SKTestSession leaks session flags across instances in-process
    session.clearTransactions()
  }

  deinit { session.clearTransactions() }

  private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "test.\(UUID().uuidString)")!
  }

  @Test
  func `an Ask-to-Buy purchase sets a pending banner, then reconcile clears it on approval`() async throws {
    try await waitForClearedStoreKitSession(session)
    session.askToBuyEnabled = true
    let service = StoreService()
    await service.load()
    #expect(service.ownedThemeIDs.isEmpty)
    let state = StoreState(service: service, defaults: freshDefaults())

    await state.purchase(productID: StoreCatalog.Theme.bundleAll) { try await $0.purchase() }
    #expect(state.pendingPurchase?.productID == StoreCatalog.Theme.bundleAll)

    try await waitForTestTransaction(in: session, productID: StoreCatalog.Theme.bundleAll)
    let pending = try #require(session.allTransactions().first {
      $0.productIdentifier == StoreCatalog.Theme.bundleAll
    })
    try session.approveAskToBuyTransaction(identifier: pending.identifier)

    try await waitUntil(timeout: .seconds(5)) {
      service.ownedThemeIDs == StoreCatalog.Theme.bundledThemeIDs
    }
    state.reconcilePendingPurchase()
    #expect(state.pendingPurchase == nil)
  }

  @Test
  func `restore transitions syncing then completed`() async {
    let service = StoreService()
    await service.load()
    let state = StoreState(service: service, defaults: freshDefaults())

    await state.restorePurchases()

    #expect(state.restoreState == .completed)
    #expect(state.errorMessage == nil)
  }

  @Test
  func `purchase returns true on a verified .purchased outcome`() async {
    let service = StoreService()
    await service.load()
    let state = StoreState(service: service, defaults: freshDefaults())

    let result = await state.purchase(productID: StoreCatalog.Theme.bundleAll) { try await $0.purchase() }

    #expect(result == true)
    #expect(state.errorMessage == nil)
    #expect(state.pendingPurchase == nil)
    #expect(service.ownedThemeIDs == StoreCatalog.Theme.bundledThemeIDs)
    #expect(state.ownsAllThemes)
    #expect(state.hasSupported)
    #expect(!state.hasTipped)
  }

  @Test
  func `tip purchase marks hasTipped and hasSupported and persists across launches`() async {
    let defaults = freshDefaults()
    let service = StoreService()
    await service.load()
    let state = StoreState(service: service, defaults: defaults)

    let result = await state.purchase(productID: StoreCatalog.Tip.coffee) { try await $0.purchase() }

    #expect(result == true)
    #expect(state.hasTipped)
    #expect(state.hasSupported)
    #expect(!state.ownsAllThemes)

    let relaunched = StoreState(service: service, defaults: defaults)
    #expect(relaunched.hasTipped)
    #expect(relaunched.hasSupported)
  }

  @Test
  func `load detects a prior finished tip from StoreKit history with empty UserDefaults`() async {
    let firstService = StoreService()
    await firstService.load()
    let firstState = StoreState(service: firstService, defaults: freshDefaults())
    let purchased = await firstState.purchase(productID: StoreCatalog.Tip.coffee) { try await $0.purchase() }
    #expect(purchased)

    let freshService = StoreService()
    let freshState = StoreState(service: freshService, defaults: freshDefaults())
    await freshService.load()

    #expect(freshService.hasTipPurchaseHistory)
    #expect(freshState.hasTipped)
    #expect(freshState.hasSupported)
  }

  @Test
  func `purchase returns false on .userCancelled without setting an error or pending banner`() async {
    let service = StoreService()
    await service.load()
    let state = StoreState(service: service, defaults: freshDefaults())

    // SKTestSession exposes no `.userCancelled` `Product.PurchaseResult`; the purchase closure
    // stubs it so this branch is reachable from tests.
    let result = await state.purchase(productID: StoreCatalog.Theme.bundleAll) { _ in .userCancelled }

    #expect(result == false)
    #expect(state.errorMessage == nil)
    #expect(state.pendingPurchase == nil)
  }

  @Test
  func `an unrelated .purchased does not clear an in-flight pending purchase`() async throws {
    // Ask-to-Buy on while the bundle is bought: outcome is .pending, banner is set.
    try await waitForClearedStoreKitSession(session)
    session.askToBuyEnabled = true
    let service = StoreService()
    await service.load()
    #expect(service.ownedThemeIDs.isEmpty)
    let state = StoreState(service: service, defaults: freshDefaults())

    _ = await state.purchase(productID: StoreCatalog.Theme.bundleAll) { try await $0.purchase() }
    #expect(state.pendingPurchase?.productID == StoreCatalog.Theme.bundleAll)

    // Ask-to-Buy off so the next purchase completes immediately.
    session.askToBuyEnabled = false
    let coffeeResult = await state.purchase(productID: StoreCatalog.Tip.coffee) { try await $0.purchase() }

    #expect(coffeeResult == true)
    // Clearing the pending banner is gated on matching productID, so completing an
    // unrelated tip purchase leaves the bundle's banner intact.
    #expect(state.pendingPurchase?.productID == StoreCatalog.Theme.bundleAll)
  }

  @Test
  func `restore that the user cancels maps to .cancelled, not .completed`() async {
    let service = StoreService()
    await service.load()
    // AppStore.sync() cannot be made to throw userCancelled from SKTestSession; the seam
    // throws on its behalf so the `.cancelled` arm of `RestoreOutcome` is reachable.
    service.appStoreSyncForTesting = { throw StoreKitError.userCancelled }
    let state = StoreState(service: service, defaults: freshDefaults())

    await state.restorePurchases()

    #expect(state.restoreState == .cancelled)
    #expect(state.errorMessage == nil)
  }
}
