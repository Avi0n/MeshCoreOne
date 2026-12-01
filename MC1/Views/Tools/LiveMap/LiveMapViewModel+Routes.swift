import CoreLocation
import Foundation
import MC1Services

extension LiveMapViewModel {
  /// Builds the node index for `key`. SwiftUI cancels a superseded build, so the
  /// result installs only when the task is still active and `key` is the latest request.
  func rebuildIndex(for key: LiveMapIndexKey) async {
    requestedIndexKey = key
    guard let radioID = key.radioID else {
      installIndex(.empty, radioID: nil)
      return
    }
    let nodes: (contacts: [ContactDTO], discovered: [DiscoveredNodeDTO])
    do {
      guard let fetched = try await fetchIndexNodes(radioID: radioID) else {
        guard !Task.isCancelled, requestedIndexKey == key else { return }
        installIndex(.empty, radioID: nil)
        return
      }
      nodes = fetched
    } catch is CancellationError {
      return
    } catch {
      logIndexFailure(error)
      return
    }
    guard !Task.isCancelled, requestedIndexKey == key else { return }
    installIndex(
      LiveMapNodeIndex(contacts: nodes.contacts, discoveredNodes: nodes.discovered),
      radioID: radioID
    )
    frameRepeatersIfNeeded()
  }

  /// Nil while disconnected.
  private func fetchIndexNodes(radioID: UUID) async throws -> (contacts: [ContactDTO], discovered: [DiscoveredNodeDTO])? {
    #if DEBUG
      if let fetchIndexNodesForTesting {
        return try await fetchIndexNodesForTesting(radioID)
      }
    #endif
    guard let dataStore else { return nil }
    let contacts = try await dataStore.fetchContacts(radioID: radioID)
    try Task.checkCancellation()
    let discovered = try await dataStore.fetchDiscoveredNodes(radioID: radioID)
    return (contacts, discovered)
  }

  func installIndex(_ index: LiveMapNodeIndex, radioID: UUID?) {
    nodeIndex = index
    indexRadioID = radioID
    indexVersion += 1
  }

  /// Matches the anchor cached routes terminate on so the radio dot stays aligned when zoomed in.
  func displayRadioLocation(for location: CLLocationCoordinate2D?) -> CLLocationCoordinate2D? {
    guard let location else { return nil }
    return routeCacheKey.updated(indexVersion: indexVersion, location: location).anchor
  }

  /// The route for an arrival, resolved on first use. The cache is valid for one
  /// `LiveMapRouteCacheKey` and clears when the index or rounded anchor changes.
  func route(for entry: RxLogEntryDTO) -> LiveMapRoute {
    let key = routeCacheKey.updated(indexVersion: indexVersion, location: radioLocation)
    if key != routeCacheKey {
      routeCache.removeAll()
      routeCacheKey = key
    }
    if let cached = routeCache[entry.id] {
      return cached
    }
    let route = LiveMapRouteResolver.route(for: entry, index: nodeIndex, radioLocation: key.anchor)
    routeCache[entry.id] = route
    return route
  }

  #if DEBUG
    var routeCacheCountForTesting: Int {
      routeCache.count
    }
  #endif
}
