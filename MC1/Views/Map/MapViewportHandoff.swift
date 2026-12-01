import Foundation

/// Tracks the newest ready map renderer across paired/sheet layout remounts so an old
/// tearing-down map cannot overwrite a live viewport snapshot.
struct MapViewportHandoff {
  private(set) var viewport: MapViewportSnapshot?
  private var renderers: [UUID] = []
  private var viewportRendererID: UUID?

  mutating func mount(_ id: UUID) {
    renderers.removeAll { $0 == id }
    renderers.append(id)
  }

  mutating func unmount(_ id: UUID) {
    renderers.removeAll { $0 == id }
  }

  mutating func markReady(renderer id: UUID) {
    guard renderers.last == id else { return }
    viewportRendererID = id
  }

  mutating func capture(_ snapshot: MapViewportSnapshot, renderer id: UUID) {
    guard viewportRendererID == id else { return }
    viewport = snapshot
  }
}
