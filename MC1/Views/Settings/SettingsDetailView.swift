import SwiftUI

/// Renders the destination for a `SettingsDetail`. Used as the split detail
/// root by `SettingsView`.
struct SettingsDetailView: View {
  let detail: SettingsDetail
  let descendantPath: [SettingsSubpage]
  let requestNameEdit: SettingsEditorPresentation.NameRequest
  let requestRegionAdd: SettingsEditorPresentation.RegionRequest
  let requestImportKey: () -> Void
  let requestRegenerateIdentity: () -> Void
  let backupPresentation: SettingsBackupPresentation?
  let configImport: NodeConfigImportViewModel

  var body: some View {
    switch detail {
    case .deviceInfo:
      DeviceInfoView(requestNameEdit: requestNameEdit)
    case .radio:
      RadioSettingsView()
    case .location:
      LocationSettingsView()
    case .connection:
      ConnectionSettingsView(descendantPath: descendantPath)
    case .advanced:
      AdvancedSettingsView(
        descendantPath: descendantPath,
        requestRegionAdd: requestRegionAdd,
        configImport: configImport,
        onRequestImportKey: requestImportKey,
        onRequestRegenerateIdentity: requestRegenerateIdentity
      )
    case .notifications:
      NotificationSettingsView()
    case .chats:
      ChatSettingsView()
    case .blocksAndFilters:
      BlocksAndFiltersSettingsView()
    case .appearance:
      AppearanceView()
    case .maps:
      MapsSettingsView()
    case .language:
      LanguageSettingsView()
    case .backup:
      if let backupPresentation {
        BackupRestoreView(presentation: backupPresentation)
      }
    case .support:
      SupportDevelopmentView()
    case .feedback:
      FeedbackView()
    }
  }
}
