import MC1Services
import SwiftUI

struct ChatSettingsView: View {
  @Environment(\.appTheme) private var theme
  @AppStorage(AppStorageKey.replyWithQuote.rawValue) private var replyWithQuote = AppStorageKey.defaultReplyWithQuote
  @AppStorage(AppStorageKey.messageRetentionDays.rawValue)
  private var messageRetentionDays = AppStorageKey.defaultMessageRetentionDays

  private var currentRetentionPeriod: MessageRetentionPeriod {
    MessageRetentionPeriod(storedRawValue: messageRetentionDays)
  }

  var body: some View {
    List {
      Section {
        Toggle(isOn: $replyWithQuote) {
          TintedLabel(L10n.Settings.ReplyWithQuote.toggle, systemImage: "text.quote")
        }
      } footer: {
        Text(L10n.Settings.ReplyWithQuote.footer)
      }
      .themedRowBackground(theme)

      Section {
        NavigationLink(value: SettingsSubpage.quickReplies) {
          TintedLabel(L10n.Settings.QuickReplies.title, systemImage: "text.bubble")
        }
      }
      .themedRowBackground(theme)

      LinkPreviewSettingsSection()
      MapPreviewSettingsSection()
      MessagesSettingsSection()

      Section(L10n.Settings.Settings.MessageHistory.header) {
        NavigationLink(value: SettingsSubpage.keepMessages) {
          HStack {
            TintedLabel(L10n.Settings.Settings.MessageHistory.keepMessages, systemImage: "clock")
            Spacer()
            Text(currentRetentionPeriod.localizedLabel)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityValue(currentRetentionPeriod.localizedLabel)
      }
      .themedRowBackground(theme)

      RadioCleanupSection()
    }
    .themedCanvas(theme)
    .settingsSubpageDestinations()
    .navigationTitle(L10n.Settings.ChatSettings.title)
    .navigationBarTitleDisplayMode(.inline)
  }
}
