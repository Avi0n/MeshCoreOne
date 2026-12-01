import SwiftUI

/// Back, while the sheet hides the system back button, and the sound toggle.
struct LiveMapToolbar: ToolbarContent {
  let showsBack: Bool
  let onBack: () -> Void
  let soundEngine: LiveMapSoundEngine

  var body: some ToolbarContent {
    if showsBack {
      ToolbarItem(placement: .navigation) {
        Button(action: onBack) {
          Label(L10n.Tools.Tools.LiveMap.back, systemImage: "chevron.left")
        }
        .accessibilityLabel(L10n.Tools.Tools.LiveMap.back)
      }
    }
    if #available(iOS 27, *) {
      soundItem.visibilityPriority(.low)
    } else {
      soundItem
    }
  }

  /// Titled "Sound" so it still names itself when it moves into the overflow menu.
  private var soundItem: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button {
        soundEngine.isEnabled.toggle()
      } label: {
        Label(
          L10n.Tools.Tools.LiveMap.Accessibility.sound,
          systemImage: soundEngine.isEnabled ? "speaker.wave.2" : "speaker.slash"
        )
      }
      .accessibilityValue(soundEngine.isEnabled ? L10n.Tools.Tools.LiveMap.Accessibility.soundOn : L10n.Tools.Tools.LiveMap.Accessibility.soundOff)
    }
  }
}
