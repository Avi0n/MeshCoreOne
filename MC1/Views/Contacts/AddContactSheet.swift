import MC1Services
import os
import SwiftUI

/// Sheet for manually adding a contact or scanning a QR code
struct AddContactSheet: View {
  @Environment(\.appState) private var appState
  @Environment(\.appTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @State private var selectedType: ContactType = .chat
  @State private var contactName = ""
  @State private var publicKeyHex = ""
  @State private var showScanner = false
  @State private var existingContact: ContactDTO?
  @State private var isSubmitting = false
  @State private var errorMessage: String?

  private struct ExistingLookupKey: Equatable {
    let hex: String
    let radioID: UUID?
  }

  private let logger = Logger(subsystem: "com.mc1", category: "AddContactSheet")

  // MARK: - Validation

  private var normalizedPublicKeyHex: String {
    publicKeyHex.filter(\.isHexDigit).lowercased()
  }

  private var isValidPublicKey: Bool {
    normalizedPublicKeyHex.count == Constants.publicKeyHexLength
  }

  private var canAdd: Bool {
    !contactName.isEmpty && isValidPublicKey && !isSubmitting
  }

  private var existingLookupKey: ExistingLookupKey {
    ExistingLookupKey(hex: normalizedPublicKeyHex, radioID: appState.currentRadioID)
  }

  // MARK: - Body

  var body: some View {
    NavigationStack {
      Form {
        ScannerSection(showScanner: $showScanner)
          .themedRowBackground(theme)

        TypePickerSection(selectedType: $selectedType)
          .themedRowBackground(theme)

        NameInputSection(contactName: $contactName)
          .themedRowBackground(theme)

        PublicKeyInputSection(
          publicKeyHex: $publicKeyHex,
          normalizedCount: normalizedPublicKeyHex.count,
          isValid: isValidPublicKey,
          isAlreadyAdded: existingContact != nil
        )
        .themedRowBackground(theme)

        PasteURLSection { result in
          contactName = result.name
          publicKeyHex = result.publicKey.hexString
          selectedType = result.contactType
          errorMessage = nil
        }
        .themedRowBackground(theme)

        if let errorMessage {
          ErrorSection(message: errorMessage)
            .themedRowBackground(theme)
        }
      }
      .themedCanvas(theme)
      .navigationTitle(L10n.Contacts.Contacts.Add.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.Contacts.Contacts.Common.cancel) {
            dismiss()
          }
        }

        ToolbarItem(placement: .confirmationAction) {
          if let existingContact {
            Button(L10n.Contacts.Contacts.Add.view) {
              guard existingContact.radioID == appState.currentRadioID else {
                self.existingContact = nil
                return
              }
              appState.navigation.navigateToContactDetail(existingContact)
              dismiss()
            }
            .disabled(isSubmitting)
          } else {
            Button(L10n.Contacts.Contacts.Add.add) {
              Task {
                await handleAdd()
              }
            }
            .disabled(!canAdd)
          }
        }
      }
      .navigationDestination(isPresented: $showScanner) {
        ScanContactQRView { contact in
          appState.navigation.navigateToContactDetail(contact)
          showScanner = false
          dismiss()
        }
      }
      .task(id: existingLookupKey) {
        existingContact = nil
        let found = await Self.resolveExistingContact(
          normalizedPublicKeyHex: existingLookupKey.hex,
          radioID: existingLookupKey.radioID,
          dataStore: appState.services?.dataStore ?? appState.offlineDataStore
        )
        guard !Task.isCancelled else { return }
        existingContact = found
      }
      .disabled(isSubmitting)
    }
  }

  // MARK: - Actions

  @MainActor
  static func resolveExistingContact(
    normalizedPublicKeyHex: String,
    radioID: UUID?,
    dataStore: (any ContactPersisting)?
  ) async -> ContactDTO? {
    guard normalizedPublicKeyHex.count == Constants.publicKeyHexLength,
          let radioID,
          let keyData = Data(hexString: normalizedPublicKeyHex),
          let dataStore else { return nil }
    return try? await dataStore.fetchContact(radioID: radioID, publicKey: keyData)
  }

  @MainActor
  private func handleAdd() async {
    guard let services = appState.services,
          let device = appState.connectedDevice else {
      logger.error("Services or device not available")
      errorMessage = L10n.Contacts.Contacts.Add.Error.notConnected
      return
    }

    let radioID = device.radioID
    let maxContacts = device.maxContacts

    guard let publicKeyData = Data(hexString: normalizedPublicKeyHex) else {
      logger.error("Failed to convert hex string to data: \(normalizedPublicKeyHex)")
      errorMessage = L10n.Contacts.Contacts.Add.Error.invalidFormat
      return
    }

    guard publicKeyData.count == ProtocolLimits.publicKeySize else {
      logger.error("Public key is not \(ProtocolLimits.publicKeySize) bytes: \(publicKeyData.count)")
      errorMessage = L10n.Contacts.Contacts.Add.Error.invalidSize(ProtocolLimits.publicKeySize, Constants.publicKeyHexLength)
      return
    }

    isSubmitting = true
    errorMessage = nil

    do {
      if let existing = try await services.dataStore.fetchContact(radioID: radioID, publicKey: publicKeyData) {
        appState.navigation.navigateToContactDetail(existing)
        dismiss()
        return
      }

      let currentTimestamp = UInt32(Date.now.timeIntervalSince1970)

      let contactFrame = ContactFrame(
        publicKey: publicKeyData,
        type: selectedType,
        flags: 0,
        outPathLength: PacketBuilder.floodPathSentinel,
        outPath: Data(),
        name: contactName,
        lastAdvertTimestamp: 0, // Never advertised
        latitude: 0,
        longitude: 0,
        lastModified: currentTimestamp
      )

      logger.info("Adding contact: \(contactName) (\(publicKeyData.hexString))")
      try await services.contactService.addOrUpdateContact(radioID: radioID, contact: contactFrame)
      logger.info("Contact added successfully")

      dismiss()
    } catch ContactServiceError.contactTableFull {
      logger.error("Node list is full")
      errorMessage = L10n.Contacts.Contacts.Add.Error.nodeListFull(Int(maxContacts))
      isSubmitting = false
    } catch {
      logger.error("Failed to add contact: \(error.localizedDescription)")
      errorMessage = "\(L10n.Contacts.Contacts.Common.error): \(error.userFacingMessage)"
      isSubmitting = false
    }
  }
}

// MARK: - Constants

private enum Constants {
  static let publicKeyHexLength = ProtocolLimits.publicKeySize * 2
}

// MARK: - Scanner Section

private struct ScannerSection: View {
  @Binding var showScanner: Bool

  var body: some View {
    Section {
      Button {
        showScanner = true
      } label: {
        Label(L10n.Contacts.Contacts.Add.scanQR, systemImage: "camera")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
    }
  }
}

// MARK: - Type Picker Section

private struct TypePickerSection: View {
  @Binding var selectedType: ContactType

  var body: some View {
    Section {
      Picker(L10n.Contacts.Contacts.Add.type, selection: $selectedType) {
        Text(L10n.Contacts.Contacts.NodeKind.chat).tag(ContactType.chat)
        Text(L10n.Contacts.Contacts.NodeKind.repeater).tag(ContactType.repeater)
        Text(L10n.Contacts.Contacts.NodeKind.room).tag(ContactType.room)
      }
      .pickerStyle(.segmented)
    } header: {
      Text(L10n.Contacts.Contacts.Add.type)
    }
  }
}

// MARK: - Name Input Section

private struct NameInputSection: View {
  @Binding var contactName: String

  var body: some View {
    Section {
      TextField(L10n.Contacts.Contacts.Add.contactName, text: $contactName)
        .textInputAutocapitalization(.words)
        .autocorrectionDisabled()
        .onChange(of: contactName) { _, newValue in
          if newValue.utf8.count > ProtocolLimits.maxUsableNameBytes {
            contactName = newValue.utf8Prefix(maxBytes: ProtocolLimits.maxUsableNameBytes)
          }
        }
    } header: {
      Text(L10n.Contacts.Contacts.Add.name)
    }
  }
}

// MARK: - Public Key Input Section

private struct PublicKeyInputSection: View {
  @Binding var publicKeyHex: String
  let normalizedCount: Int
  let isValid: Bool
  let isAlreadyAdded: Bool

  var body: some View {
    Section {
      TextField(L10n.Contacts.Contacts.Add.hexPlaceholder(Constants.publicKeyHexLength), text: $publicKeyHex)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.asciiCapable)
        .font(.system(.body, design: .monospaced))
        .onChange(of: publicKeyHex) { _, newValue in
          // Filter to hex chars only and lowercase
          let filtered = newValue.filter(\.isHexDigit).lowercased()
          if filtered != newValue {
            publicKeyHex = filtered
          }
        }

      if !publicKeyHex.isEmpty {
        HStack {
          if isAlreadyAdded {
            Label(L10n.Contacts.Contacts.Add.alreadyAdded, systemImage: "checkmark.circle.fill")
              .foregroundStyle(.secondary)
          } else if isValid {
            Label(L10n.Contacts.Contacts.Add.valid, systemImage: "checkmark.circle.fill")
              .foregroundStyle(.green)
          } else {
            Label(L10n.Contacts.Contacts.Add.characterCount(normalizedCount, Constants.publicKeyHexLength), systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
        }
        .font(.caption)
      }
    } header: {
      Text(L10n.Contacts.Contacts.Add.publicKey)
    } footer: {
      Text(L10n.Contacts.Contacts.Add.publicKeyFooter(Constants.publicKeyHexLength))
    }
  }
}

// MARK: - Error Section

private struct ErrorSection: View {
  let message: String

  var body: some View {
    Section {
      Text(message)
        .foregroundStyle(.red)
        .font(.caption)
    }
  }
}

// MARK: - Paste URL Section

private struct PasteURLSection: View {
  let onParsed: (MeshCoreURLParser.ContactResult) -> Void

  @State private var showError = false

  var body: some View {
    Section {
      Button(L10n.Contacts.Contacts.Add.pasteURL, systemImage: "doc.on.clipboard") {
        guard let clipboard = UIPasteboard.general.string,
              let result = MeshCoreURLParser.parseContactURL(clipboard) else {
          showError = true
          return
        }
        showError = false
        onParsed(result)
      }

      if showError {
        Text(L10n.Contacts.Contacts.Add.Error.invalidURL)
          .foregroundStyle(.red)
          .font(.caption)
      }
    } footer: {
      Text(L10n.Contacts.Contacts.Add.pasteURLFooter)
    }
  }
}

#Preview {
  AddContactSheet()
    .environment(\.appState, AppState())
}
