import MapKit

struct MapOutlierNotice: Identifiable, Equatable {
  let id: UUID
  let excludedCount: Int
  let fullRegion: MKCoordinateRegion

  init(id: UUID = UUID(), excludedCount: Int, fullRegion: MKCoordinateRegion) {
    self.id = id
    self.excludedCount = excludedCount
    self.fullRegion = fullRegion
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.excludedCount == rhs.excludedCount
  }
}
