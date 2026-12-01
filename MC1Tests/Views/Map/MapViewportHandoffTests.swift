import Foundation
@testable import MC1
import Testing

@MainActor
@Suite("MapViewportHandoff")
struct MapViewportHandoffTests {
  private let firstViewport = MapViewportSnapshot(
    latitude: 37.8, longitude: -122.3, zoom: 12, bearing: 40, pitch: 0
  )
  private let movedViewport = MapViewportSnapshot(
    latitude: 38.0, longitude: -122.0, zoom: 13, bearing: 15, pitch: 0
  )

  @Test
  func `newest ready renderer owns captures while retiring renderer keeps capturing until replaced`() {
    let handoff = MapViewportHandoff()
    let first = UUID()
    let replacement = UUID()

    handoff.mount(first)
    handoff.markReady(renderer: first)
    handoff.capture(firstViewport, renderer: first)
    #expect(handoff.viewport == firstViewport)

    handoff.mount(replacement)
    handoff.markReady(renderer: first)
    handoff.capture(movedViewport, renderer: first)
    #expect(handoff.viewport == movedViewport)

    handoff.unmount(first)
    handoff.capture(firstViewport, renderer: first)
    #expect(handoff.viewport == firstViewport)

    handoff.markReady(renderer: replacement)
    handoff.capture(movedViewport, renderer: replacement)
    handoff.capture(firstViewport, renderer: first)
    #expect(handoff.viewport == movedViewport)
  }

  @Test
  func `end clears ownership and rejects later mounts and captures`() {
    let handoff = MapViewportHandoff()
    let renderer = UUID()

    handoff.mount(renderer)
    handoff.markReady(renderer: renderer)
    handoff.end()
    handoff.mount(renderer)
    handoff.markReady(renderer: renderer)
    handoff.capture(firstViewport, renderer: renderer)

    #expect(handoff.viewport == nil)
  }
}
