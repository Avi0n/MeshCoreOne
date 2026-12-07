import SwiftUI

struct QuickRepliesSettingsSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      QuickRepliesSettingsView()
        .toolbar {
          if #available(iOS 26, *) {
            ToolbarItem(placement: .cancellationAction) {
              Button(role: .close) {
                dismiss()
              }
            }
          } else {
            ToolbarItem(placement: .confirmationAction) {
              Button(L10n.Localizable.Common.done) {
                dismiss()
              }
            }
          }
        }
    }
    .presentationDetents([.large])
    .presentationSizing(.page)
  }
}
