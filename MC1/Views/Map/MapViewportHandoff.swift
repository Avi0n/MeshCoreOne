import Foundation

/// Tracks the newest ready map renderer across paired/sheet layout remounts so an old
/// tearing-down map cannot overwrite a live viewport snapshot.
@MainActor
final class MapViewportHandoff {
  private(set) var viewport: MapViewportSnapshot?
  private var renderers: [UUID] = []
  private var viewportRendererID: UUID?
  private var hasEnded = false

  init(initialViewport: MapViewportSnapshot? = nil) {
    viewport = initialViewport
  }

  func mount(_ id: UUID) {
    guard !hasEnded else { return }
    renderers.removeAll { $0 == id }
    renderers.append(id)
  }

  func unmount(_ id: UUID) {
    renderers.removeAll { $0 == id }
  }

  func markReady(renderer id: UUID) {
    guard !hasEnded, renderers.last == id else { return }
    viewportRendererID = id
  }

  func capture(_ snapshot: MapViewportSnapshot, renderer id: UUID) {
    guard !hasEnded, viewportRendererID == id else { return }
    viewport = snapshot
  }

  func end() {
    hasEnded = true
    renderers.removeAll()
    viewportRendererID = nil
  }
}
