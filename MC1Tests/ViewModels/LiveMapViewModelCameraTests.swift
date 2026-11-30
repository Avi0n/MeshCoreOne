import CoreLocation
import Foundation
import MapKit
@testable import MC1
import Testing

@MainActor
@Suite("LiveMapViewModel camera")
struct LiveMapViewModelCameraTests {
  private let region = MKCoordinateRegion(
    center: CLLocationCoordinate2D(latitude: 37.8, longitude: -122.3),
    span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
  )

  @Test
  func `a user pan is stored without becoming a camera command`() {
    let viewModel = LiveMapViewModel()
    viewModel.center(on: CLLocationCoordinate2D(latitude: 40, longitude: -105))
    let version = viewModel.cameraRegionVersion

    viewModel.acceptUserCameraRegion(region)

    #expect(viewModel.cameraRegion?.center.latitude == region.center.latitude)
    #expect(viewModel.cameraRegionVersion == version)
  }

  @Test
  func `a replacement map keeps the viewport and an old map's capture is ignored`() {
    let viewModel = LiveMapViewModel()
    let first = UUID()
    let replacement = UUID()
    let original = MapViewportSnapshot(latitude: 37.8, longitude: -122.3, zoom: 12, bearing: 40, pitch: 0)
    viewModel.mountMapRenderer(first)
    viewModel.viewportReady(renderer: first)
    viewModel.captureViewport(original, renderer: first)

    viewModel.mountMapRenderer(replacement)
    viewModel.viewportReady(renderer: first)
    #expect(viewModel.viewport == original)

    viewModel.viewportReady(renderer: replacement)
    let moved = MapViewportSnapshot(latitude: 38, longitude: -122, zoom: 13, bearing: 0, pitch: 0)
    viewModel.captureViewport(moved, renderer: replacement)
    viewModel.captureViewport(original, renderer: first)
    viewModel.unmountMapRenderer(first)

    #expect(viewModel.viewport == moved)
  }

  @Test
  func `the radio is framed once`() {
    let viewModel = LiveMapViewModel()
    viewModel.frameRadioIfNeeded(at: nil)
    #expect(viewModel.cameraRegionVersion == 0)

    viewModel.frameRadioIfNeeded(at: CLLocationCoordinate2D(latitude: 40, longitude: -105))
    viewModel.frameRadioIfNeeded(at: CLLocationCoordinate2D(latitude: 41, longitude: -105))

    #expect(viewModel.cameraRegionVersion == 1)
    #expect(viewModel.cameraRegion?.center.latitude == 40)
  }

  @Test
  func `fitting traffic that places nothing beyond the radio frames the radio`() {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let viewModel = LiveMapViewModel()
    viewModel.configure(rxLogService: { nil }, dataStore: { nil }, radioID: { nil }, radioLocation: { radio })
    viewModel.receive(LiveMapFixtures.floodEntry(path: [0x42]))

    viewModel.frameTraffic()

    #expect(viewModel.cameraRegion?.center.latitude == radio.latitude)
    #expect(viewModel.cameraRegion?.span.latitudeDelta == LiveMapViewModel.radioSpan)
  }
}
