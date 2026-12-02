import CoreLocation
import MapKit
@testable import MC1
import Testing

struct CoordinateBoundingRegionTests {
  @Test
  func `toMLNCoordinateBounds clamps latitudes at plus or minus 90 degrees`() {
    let nearNorthPole = MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: 89.99, longitude: 10),
      span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
    )
    let northBounds = nearNorthPole.toMLNCoordinateBounds()
    #expect(northBounds.ne.latitude == 90)
    #expect(northBounds.sw.latitude >= -90 && northBounds.sw.latitude <= 90)

    let nearSouthPole = MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: -89.99, longitude: -10),
      span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
    )
    let southBounds = nearSouthPole.toMLNCoordinateBounds()
    #expect(southBounds.sw.latitude == -90)
    #expect(southBounds.ne.latitude >= -90 && southBounds.ne.latitude <= 90)
  }
}
