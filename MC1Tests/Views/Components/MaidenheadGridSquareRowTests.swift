@testable import MC1
import Testing

@Suite("Maidenhead grid square row")
struct MaidenheadGridSquareRowTests {
  @Test
  func `accessibility string marks characters to be spelled out`() {
    let attributed = MaidenheadGridSquareRow.spelledOutAccessibilityString(for: "CN87uo")
    #expect(String(attributed.characters) == "CN87uo")
    #expect(attributed.accessibilitySpeechSpellsOutCharacters == true)
  }
}
