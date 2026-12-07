import MC1Services
import SwiftUI

struct KeepMessagesView: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @AppStorage(AppStorageKey.messageRetentionDays.rawValue)
  private var storedRetentionDays = AppStorageKey.defaultMessageRetentionDays

  @State private var viewModel = KeepMessagesViewModel()

  private var selectedPeriod: MessageRetentionPeriod {
    MessageRetentionPeriod(storedRawValue: storedRetentionDays)
  }

  private var isPruning: Bool {
    viewModel.isPruning || appState.isApplyingMessageRetention
  }

  private var isBusy: Bool {
    viewModel.isBusy || appState.isApplyingMessageRetention
  }

  private var isConfirmingBinding: Binding<Bool> {
    Binding(
      get: { viewModel.isConfirmationPresented },
      set: { viewModel.setConfirmationPresented($0) }
    )
  }

  var body: some View {
    List {
      if isPruning {
        Section {
          HStack(spacing: 12) {
            ProgressView()
            Text(L10n.Settings.Settings.MessageHistory.deleting)
              .foregroundStyle(.secondary)
          }
        }
        .themedRowBackground(theme)
      }

      Section {
        ForEach(MessageRetentionPeriod.displayOrder) { option in
          let isSelected = selectedPeriod == option
          Button {
            viewModel.select(option, current: selectedPeriod)
          } label: {
            HStack {
              Text(option.localizedLabel)
                .foregroundStyle(.primary)
              Spacer()
              if isSelected {
                Image(systemName: "checkmark")
                  .fontWeight(.semibold)
                  .foregroundStyle(.tint)
                  .accessibilityHidden(true)
              }
            }
          }
          .disabled(isBusy)
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      } footer: {
        Text(L10n.Settings.Settings.MessageHistory.footer)
      }
      .themedRowBackground(theme)
    }
    .themedCanvas(theme)
    .navigationTitle(L10n.Settings.Settings.MessageHistory.keepMessages)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      configureViewModel()
    }
    .onDisappear {
      viewModel.handleDisappear()
    }
    .alert(
      L10n.Settings.Settings.MessageHistory.Alert.title,
      isPresented: isConfirmingBinding,
      presenting: viewModel.confirmation
    ) { confirmation in
      Button(L10n.Localizable.Common.cancel, role: .cancel) {
        viewModel.cancelConfirmation()
      }
      Button(L10n.Localizable.Common.delete, role: .destructive) {
        viewModel.confirmShortening(target: confirmation.target)
      }
    } message: { confirmation in
      Text(L10n.Settings.Settings.MessageHistory.Alert.message(
        confirmation.expiredCount,
        confirmation.target.localizedDuration
      ))
    }
    .errorAlert($viewModel.errorMessage)
    .sensoryFeedback(.success, trigger: storedRetentionDays)
  }

  private func configureViewModel() {
    let appState = appState
    viewModel.configure(
      countExpired: { cutoff in
        try await appState.connectionManager.persistenceStore.countMessagesOlderThan(cutoff)
      },
      setPeriod: { period in
        appState.setMessageRetentionPeriod(period)
      },
      applyPeriod: { period in
        try await appState.applyMessageRetentionPeriod(period)
      },
      isApplyingProvider: {
        appState.isApplyingMessageRetention
      }
    )
  }
}

#Preview {
  NavigationStack {
    KeepMessagesView()
      .environment(\.appState, AppState())
  }
}
