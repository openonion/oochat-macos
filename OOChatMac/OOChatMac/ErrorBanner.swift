import SwiftUI

/// A soft, readable error message with an icon and an optional action button.
/// Used for connection and chat errors instead of plain red text.
struct ErrorBanner: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
                .padding(.top, 1)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.25)))
    }
}

#Preview {
    VStack(spacing: 12) {
        ErrorBanner(message: "This address isn't valid. Agent addresses start with 0x.")
        ErrorBanner(message: "Couldn't reach this agent. Check the address and make sure the agent is running.",
                    actionTitle: "Reconnect", action: {})
    }
    .padding()
    .frame(width: 440)
}
