import MC1Services
import SwiftUI

struct TelemetrySharingView: View {
  private enum Constants {
    static let footerSpacing: CGFloat = 6
  }

  let contactID: UUID

  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @State private var state: TelemetrySharingState

  init(contactID: UUID) {
    self.contactID = contactID
    _state = State(initialValue: TelemetrySharingState(contactID: contactID))
  }

  var body: some View {
    List {
      Section {
        ForEach(TelemetryCategory.allCases, id: \.self) { category in
          if state.showsSwitch(for: category) {
            Toggle(
              category.localizedHeader,
              isOn: Binding(
                get: { state.isGranted(for: category) },
                set: { state.setCategory(category, granted: $0) }
              )
            )
            .radioDisabled(for: appState.connectionState, or: state.isSaving)
          } else {
            LabeledContent(category.localizedHeader) {
              Text(state.statusText(for: category))
                .foregroundStyle(.secondary)
            }
          }
        }
      } header: {
        if let displayName = state.contact?.displayName {
          Text(displayName)
            .textCase(nil)
        }
      } footer: {
        footerView
      }
      .themedRowBackground(theme)
    }
    .themedCanvas(theme)
    .navigationTitle(L10n.Settings.Telemetry.Sharing.title)
    .navigationBarTitleDisplayMode(.inline)
    .errorAlert($state.errorMessage)
    .onAppear {
      configureState()
      state.activate()
      Task { await state.reload() }
    }
    .onDisappear {
      state.deactivate()
    }
    .onChange(of: appState.servicesVersion) { _, _ in
      configureState()
      Task { await state.reload() }
    }
    .onChange(of: appState.contactsVersion) { _, _ in
      Task { await state.reload() }
    }
  }

  @ViewBuilder
  private var footerView: some View {
    let notes = TelemetrySharingFooter.notes(
      flags: state.displayedFlags,
      modes: state.matchingDeviceModes
    )
    if !notes.isEmpty {
      VStack(alignment: .leading, spacing: Constants.footerSpacing) {
        ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
          Text(note.localizedText)
        }
      }
    }
  }

  private func configureState() {
    let appState = appState
    state.configure(
      contactService: { appState.services?.contactService },
      dataStore: { [weak appState] in appState?.offlineDataStore },
      connectedDevice: { appState.connectedDevice },
      connectionState: { appState.connectionState }
    )
  }
}
