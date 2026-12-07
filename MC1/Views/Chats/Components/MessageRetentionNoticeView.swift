import SwiftUI

struct MessageRetentionNoticeView: View {
  let days: Int

  var body: some View {
    Text(L10n.Chats.Chats.MessageHistory.retentionNotice(days))
      .font(.caption)
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 24)
      .padding(.vertical, 12)
  }
}

#Preview {
  MessageRetentionNoticeView(days: 7)
}
