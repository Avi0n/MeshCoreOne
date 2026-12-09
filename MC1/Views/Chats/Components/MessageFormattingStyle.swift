import MC1Services
import SwiftUI

struct MessageFormattingStyle: Sendable, Equatable {
  let themeID: String
  let isDark: Bool
  let isHighContrast: Bool
  let currentUserName: String?
  let outgoingTextColor: Color
  let hashtagColor: Color
  let identityGamut: IdentityGamut
  let identityBackgroundLuminances: [Double]

  @MainActor
  init(
    theme: Theme,
    colorScheme: ColorScheme,
    contrast: ColorSchemeContrast,
    currentUserName: String? = nil
  ) {
    themeID = theme.id
    isDark = colorScheme == .dark
    isHighContrast = contrast == .increased
    self.currentUserName = currentUserName
    outgoingTextColor = theme.outgoingTextColor
    hashtagColor = theme.hashtagColor
    identityGamut = theme.identityGamut
    identityBackgroundLuminances = theme.avatarSurfaceLuminances(
      colorScheme: colorScheme,
      contrast: contrast
    )
  }

  @MainActor
  init(envInputs: EnvInputs) {
    let theme = ThemeRegistry.theme(forID: envInputs.themeID) ?? .default
    self.init(
      theme: theme,
      colorScheme: envInputs.isDark ? .dark : .light,
      contrast: envInputs.isHighContrast ? .increased : .standard,
      currentUserName: envInputs.currentUserName
    )
  }

  static func == (lhs: MessageFormattingStyle, rhs: MessageFormattingStyle) -> Bool {
    lhs.themeID == rhs.themeID
      && lhs.isDark == rhs.isDark
      && lhs.isHighContrast == rhs.isHighContrast
      && lhs.currentUserName == rhs.currentUserName
  }
}
