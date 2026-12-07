import MC1Services
import SwiftUI

struct TelemetrySettingsView: View {
  private enum Constants {
    static let avatarSize: CGFloat = 30
    static let clearTouchTargetSize: CGFloat = 44
    static let searchSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 12
    static let titleSpacing: CGFloat = 2
    static let footerSpacing: CGFloat = 6
  }

  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  @State private var state = TelemetrySettingsState()

  var body: some View {
    List {
      audienceSection

      if state.showsContactsSection {
        contactsSection
      }
    }
    .themedCanvas(theme)
    .navigationTitle(L10n.Settings.Telemetry.open)
    .navigationBarTitleDisplayMode(.inline)
    .modifier(
      LocationEveryoneConfirmationModifier(
        item: $state.pendingLocationEveryoneConfirmation,
        isShareDisabled: state.isSaving || appState.connectionState != .ready,
        onShare: { state.confirmLocationEveryone($0, onMaxRetriesExceeded: { dismiss() }) },
        onCancel: { state.cancelLocationEveryone($0) }
      )
    )
    .errorAlert($state.errorMessage)
    .retryAlert(state.retryAlert)
    .onAppear {
      configureState()
      state.activate()
      Task { await state.reloadContacts() }
    }
    .onDisappear {
      state.deactivate()
    }
    .onChange(of: appState.servicesVersion) { _, _ in
      configureState()
      Task { await state.reloadContacts() }
    }
    .onChange(of: appState.contactsVersion) { _, _ in
      Task { await state.reloadContacts() }
    }
  }

  private var audienceSection: some View {
    Section {
      ForEach(TelemetryCategory.allCases, id: \.self) { category in
        let isDisabled = state.isSaving || (category != .base && state.audience(for: .base) == .off)
        Picker(
          category.localizedHeader,
          selection: Binding(
            get: { state.audience(for: category) },
            set: { state.selectAudience($0, for: category, onMaxRetriesExceeded: { dismiss() }) }
          )
        ) {
          ForEach(TelemetryAudience.allCases, id: \.self) { audience in
            Text(audience.localizedTitle).tag(audience)
          }
        }
        .pickerStyle(.menu)
        .radioDisabled(for: appState.connectionState, or: isDisabled)
      }
    } header: {
      Text(L10n.Settings.Telemetry.whoCanRequest)
    } footer: {
      VStack(alignment: .leading, spacing: Constants.footerSpacing) {
        let lines = TelemetryCategory.settingsFooterLines(for: state.displayedModes)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(line)
        }
      }
    }
    .themedRowBackground(theme)
  }

  private var contactsSection: some View {
    Section {
      HStack(spacing: Constants.searchSpacing) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)

        TextField(L10n.Settings.Telemetry.Contacts.searchPrompt, text: $state.searchText)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .padding(.trailing, state.searchText.isEmpty ? 0 : Constants.clearTouchTargetSize)
      }
      .overlay(alignment: .trailing) {
        if !state.searchText.isEmpty {
          Button {
            state.searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
              .frame(minWidth: Constants.clearTouchTargetSize, minHeight: Constants.clearTouchTargetSize)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.Chats.Chats.Search.clear)
        }
      }

      Toggle(L10n.Settings.Telemetry.Contacts.favoritesOnly, isOn: $state.showFavoritesOnly)

      let contacts = state.filteredContacts
      if contacts.isEmpty {
        emptyStateView
      } else {
        ForEach(contacts) { contact in
          NavigationLink(value: SettingsSubpage.telemetrySharing(contactID: contact.id)) {
            contactRow(contact)
          }
        }
      }
    } header: {
      Text(L10n.Settings.Telemetry.Contacts.header)
    } footer: {
      Text(L10n.Settings.Telemetry.Contacts.footer)
    }
    .themedRowBackground(theme)
  }

  private func contactRow(_ contact: ContactDTO) -> some View {
    let summary = TelemetrySharingSummary.summarize(
      flags: contact.flags,
      modes: appState.connectedDevice?.telemetryModes
    )
    return HStack(spacing: Constants.rowSpacing) {
      ContactAvatar(contact: contact, size: Constants.avatarSize)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Constants.titleSpacing) {
        Text(contact.displayName)
          .foregroundStyle(.primary)
        Text(summary.localizedText)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer()

      if contact.isFavorite {
        Image(systemName: "star.fill")
          .font(.caption)
          .foregroundStyle(.orange)
          .accessibilityLabel(L10n.Contacts.Contacts.Row.favorite)
      }
    }
  }

  @ViewBuilder
  private var emptyStateView: some View {
    if !state.searchText.isEmpty {
      ContentUnavailableView(
        L10n.Settings.Telemetry.Contacts.noResults,
        systemImage: "magnifyingglass",
        description: Text(L10n.Settings.Telemetry.Contacts.noResultsDescription(state.searchText))
      )
    } else if state.showFavoritesOnly {
      ContentUnavailableView(
        L10n.Settings.Telemetry.Contacts.noFavorites,
        systemImage: "star.slash",
        description: Text(L10n.Settings.Telemetry.Contacts.noFavoritesDescription)
      )
    } else {
      ContentUnavailableView(
        L10n.Settings.Telemetry.Contacts.noContacts,
        systemImage: "person.2.slash",
        description: Text(L10n.Settings.Telemetry.Contacts.noContactsDescription)
      )
    }
  }

  private func configureState() {
    let appState = appState
    state.configure(
      settingsService: { appState.services?.settingsService },
      contactService: { appState.services?.contactService },
      connectedDevice: { appState.connectedDevice },
      connectionState: { appState.connectionState }
    )
  }
}

private struct LocationEveryoneConfirmationModifier: ViewModifier {
  @Binding var item: TelemetrySettingsState.LocationEveryoneConfirmation?
  let isShareDisabled: Bool
  let onShare: (TelemetrySettingsState.LocationEveryoneConfirmation) -> Void
  let onCancel: (TelemetrySettingsState.LocationEveryoneConfirmation) -> Void

  func body(content: Content) -> some View {
    if #available(iOS 27, *) {
      content.alert(
        L10n.Settings.Telemetry.Location.confirmTitle,
        item: $item
      ) { confirmation in
        alertActions(for: confirmation)
      } message: { confirmation in
        Text(alertMessage(for: confirmation))
      }
    } else {
      content.alert(
        L10n.Settings.Telemetry.Location.confirmTitle,
        isPresented: Binding(
          get: { item != nil },
          set: { isPresented in
            if !isPresented {
              item = nil
            }
          }
        ),
        presenting: item
      ) { confirmation in
        alertActions(for: confirmation)
      } message: { confirmation in
        Text(alertMessage(for: confirmation))
      }
    }
  }

  private func alertMessage(
    for confirmation: TelemetrySettingsState.LocationEveryoneConfirmation
  ) -> String {
    confirmation.baseAudience == .contacts
      ? L10n.Settings.Telemetry.Location.confirmMessageContacts
      : L10n.Settings.Telemetry.Location.confirmMessage
  }

  @ViewBuilder
  private func alertActions(
    for confirmation: TelemetrySettingsState.LocationEveryoneConfirmation
  ) -> some View {
    Button(L10n.Settings.Telemetry.Location.confirmShare) {
      onShare(confirmation)
    }
    .disabled(isShareDisabled)
    Button(L10n.Localizable.Common.cancel, role: .cancel) {
      onCancel(confirmation)
    }
  }
}
