import CoreLocation
import Foundation
import MapKit
@testable import MC1
import MC1Services
import Testing

@MainActor
@Suite("LiveMapViewModel camera")
struct LiveMapViewModelCameraTests {
  private let radioID = UUID()

  private func makeViewModel(
    radio: @escaping @MainActor () -> CLLocationCoordinate2D?,
    contacts: [ContactDTO]
  ) -> LiveMapViewModel {
    let viewModel = LiveMapViewModel()
    viewModel.configure(rxLogService: { nil }, dataStore: { nil }, radioID: { [radioID] in radioID }, radioLocation: radio)
    viewModel.fetchIndexNodesForTesting = { _ in (contacts, []) }
    return viewModel
  }

  private func covers(_ region: MKCoordinateRegion?, _ coordinate: CLLocationCoordinate2D) -> Bool {
    guard let region else { return false }
    return abs(coordinate.latitude - region.center.latitude) <= region.span.latitudeDelta / 2
      && abs(coordinate.longitude - region.center.longitude) <= region.span.longitudeDelta / 2
  }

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
  func `a viewport change reapplies the last command until the user moves the map`() {
    let viewModel = LiveMapViewModel()
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    viewModel.center(on: radio)
    let version = viewModel.cameraRegionVersion

    viewModel.reapplyCameraIfUntouched()
    #expect(viewModel.cameraRegionVersion == version + 1)
    #expect(viewModel.cameraRegion?.center.latitude == radio.latitude)

    viewModel.acceptUserCameraRegion(region)
    viewModel.reapplyCameraIfUntouched()
    #expect(viewModel.cameraRegionVersion == version + 1)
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
  func `opening fits every repeater and the radio once`() async {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let contacts = [
      LiveMapFixtures.contact(0x10, 0x01, "North", latitude: 41.5, longitude: -104),
      LiveMapFixtures.contact(0x11, 0x01, "West", latitude: 39.5, longitude: -107),
    ]
    let viewModel = makeViewModel(radio: { radio }, contacts: contacts)
    viewModel.frameRadioIfNeeded(at: radio)

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))

    let fitted = viewModel.cameraRegionVersion
    #expect(fitted == 2)
    for coordinate in contacts.map(\.coordinate) + [radio] {
      #expect(covers(viewModel.cameraRegion, coordinate))
    }

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 1))
    viewModel.frameRadioIfNeeded(at: radio)
    #expect(viewModel.cameraRegionVersion == fitted)
  }

  @Test
  func `a radio fix after the repeaters are fitted keeps the fit`() async {
    let contacts = [
      LiveMapFixtures.contact(0x10, 0x01, "North", latitude: 41.5, longitude: -104),
      LiveMapFixtures.contact(0x11, 0x01, "West", latitude: 39.5, longitude: -107),
    ]
    let viewModel = makeViewModel(radio: { nil }, contacts: contacts)

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    viewModel.frameRadioIfNeeded(at: CLLocationCoordinate2D(latitude: 40, longitude: -105))

    #expect(viewModel.cameraRegionVersion == 1)
    #expect(viewModel.cameraRegion?.span.latitudeDelta != LiveMapViewModel.radioSpan)
  }

  @Test
  func `a lone repeater without a radio fix is centered`() async {
    let contacts = [LiveMapFixtures.contact(0x10, 0x01, "Only", latitude: 41.5, longitude: -104)]
    let viewModel = makeViewModel(radio: { nil }, contacts: contacts)

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))

    #expect(viewModel.cameraRegion?.center.latitude == 41.5)
    #expect(viewModel.cameraRegion?.span.latitudeDelta == LiveMapViewModel.radioSpan)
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

  @Test
  func `a user pan prevents late radio or repeater framing from jumping the camera`() async {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let contacts = [
      LiveMapFixtures.contact(0x10, 0x01, "North", latitude: 41.5, longitude: -104),
      LiveMapFixtures.contact(0x11, 0x01, "West", latitude: 39.5, longitude: -107),
    ]
    let viewModel = makeViewModel(radio: { radio }, contacts: contacts)
    viewModel.acceptUserCameraRegion(region)
    let version = viewModel.cameraRegionVersion

    viewModel.frameRadioIfNeeded(at: radio)
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))

    #expect(viewModel.cameraRegionVersion == version)
    #expect(viewModel.cameraRegion?.center.latitude == region.center.latitude)
  }

  @Test
  func `outlier repeater is excluded from initial fit, triggers notice, and expands via showAllFromOutlierNotice`() async throws {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let local = LiveMapFixtures.contact(0x10, 0x01, "Local", latitude: 40.5, longitude: -104.5)
    let troll = LiveMapFixtures.contact(0x11, 0x01, "Troll", latitude: -75.0, longitude: 0.0)
    let viewModel = makeViewModel(radio: { radio }, contacts: [local, troll])

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))

    let notice = try #require(viewModel.outlierNotice)
    #expect(notice.excludedCount == 1)
    #expect(covers(viewModel.cameraRegion, local.coordinate))
    #expect(!covers(viewModel.cameraRegion, troll.coordinate))

    viewModel.reapplyCameraIfUntouched()
    #expect(viewModel.outlierNotice?.id == notice.id)

    viewModel.showAllFromOutlierNotice()
    #expect(viewModel.outlierNotice == nil)
    #expect(covers(viewModel.cameraRegion, troll.coordinate))
  }

  @Test
  func `only an outlier repeater beside the radio falls back to radioSpan and emits notice`() async {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let troll = LiveMapFixtures.contact(0x11, 0x01, "Troll", latitude: -75.0, longitude: 0.0)
    let viewModel = makeViewModel(radio: { radio }, contacts: [troll])

    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))

    #expect(viewModel.cameraRegion?.center.latitude == radio.latitude)
    #expect(viewModel.cameraRegion?.span.latitudeDelta == LiveMapViewModel.radioSpan)
    #expect(viewModel.outlierNotice?.excludedCount == 1)
  }

  @Test
  func `repeated traffic through one outlier repeater counts once and filter change clears notice`() {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let troll = LiveMapFixtures.contact(0x42, 0x01, "Troll", latitude: -75.0, longitude: 0.0)
    let viewModel = LiveMapViewModel()
    viewModel.configure(rxLogService: { nil }, dataStore: { nil }, radioID: { nil }, radioLocation: { radio })
    viewModel.installIndex(LiveMapNodeIndex(contacts: [troll], discoveredNodes: []), radioID: nil)

    for _ in 0..<5 {
      viewModel.receive(LiveMapFixtures.floodEntry(payloadType: .groupText, path: [0x42]))
    }

    viewModel.frameTraffic()
    #expect(viewModel.outlierNotice?.excludedCount == 1)

    viewModel.setHidden(true, for: .groupText)
    #expect(viewModel.outlierNotice == nil)
  }

  @Test
  func `background index rebuild suppresses notice and deactivate or pan clears active notice`() async {
    let radio = CLLocationCoordinate2D(latitude: 40, longitude: -105)
    let local = LiveMapFixtures.contact(0x10, 0x01, "Local", latitude: 40.5, longitude: -104.5)
    let troll = LiveMapFixtures.contact(0x11, 0x01, "Troll", latitude: -75.0, longitude: 0.0)
    let viewModel = makeViewModel(radio: { radio }, contacts: [local, troll])

    viewModel.deactivate()
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 0))
    #expect(viewModel.outlierNotice == nil)

    viewModel.activate()
    viewModel.hasFramedRepeaters = false
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 1))
    #expect(viewModel.outlierNotice != nil)

    viewModel.acceptUserCameraRegion(region)
    #expect(viewModel.outlierNotice == nil)

    viewModel.center(on: radio)
    viewModel.hasFramedRepeaters = false
    await viewModel.rebuildIndex(for: LiveMapIndexKey(radioID: radioID, contactsVersion: 2))
    #expect(viewModel.outlierNotice != nil)
    viewModel.deactivate()
    #expect(viewModel.outlierNotice == nil)
  }
}
