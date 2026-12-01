import CoreLocation
import Foundation
@testable import MC1
@testable import MC1Services
import Testing

@MainActor
@Suite("AppState radioLocation")
struct AppStateRadioLocationTests {
  private func makeDevice(latitude: Double, longitude: Double) -> DeviceDTO {
    DeviceDTO(from: Device(
      radioID: UUID(),
      publicKey: Data(repeating: 0x01, count: ProtocolLimits.publicKeySize),
      nodeName: "Radio",
      latitude: latitude,
      longitude: longitude
    ))
  }

  @Test
  func `prefers a located device over the phone`() {
    let device = makeDevice(latitude: 40.0, longitude: -105.0)
    let phone = CLLocation(latitude: 37.8, longitude: -122.4)

    let coordinate = AppState.radioLocation(device: device, phone: phone)

    #expect(coordinate?.latitude == 40.0)
    #expect(coordinate?.longitude == -105.0)
  }

  @Test
  func `falls back to the phone when the device is missing or unlocated`() {
    let unlocated = makeDevice(latitude: 0, longitude: 0)
    let phone = CLLocation(latitude: 37.8, longitude: -122.4)

    let fromUnlocated = AppState.radioLocation(device: unlocated, phone: phone)
    let fromNilDevice = AppState.radioLocation(device: nil, phone: phone)

    #expect(fromUnlocated?.latitude == 37.8)
    #expect(fromUnlocated?.longitude == -122.4)
    #expect(fromNilDevice?.latitude == 37.8)
    #expect(fromNilDevice?.longitude == -122.4)
    #expect(AppState.radioLocation(device: nil, phone: nil) == nil)
  }
}
