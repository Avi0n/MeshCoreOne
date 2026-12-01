import Foundation
@testable import MC1
import Testing

@Suite("LiveMapSound")
struct LiveMapSoundTests {
  @Test(arguments: LiveMapSound.allCases)
  func `each sound ships in the app bundle`(sound: LiveMapSound) {
    #expect(Bundle.main.url(forResource: sound.rawValue, withExtension: LiveMapSound.fileExtension) != nil)
  }
}
