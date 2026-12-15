import SwiftUI
import SharedCore

/// One line under the chat title, e.g. "● Running · Remote · via relay".
struct SessionPresenceView: View {
    let presence: SessionPresence
    /// Shown instead of the activity while connecting, e.g. "Reconnecting…".
    let statusText: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(activity).fontWeight(.semibold)
            if let route = presence.routeLabel {
                Text("·")
                Text(route)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var activity: String {
        switch presence.activity {
        case .offline, .connecting: statusText
        case .idle, .running, .waitingForYou: presence.activityLabel
        }
    }

    private var color: Color {
        switch presence.activity {
        case .offline: .gray
        case .connecting: .yellow
        case .idle: .green
        case .running: .blue
        case .waitingForYou: .orange
        }
    }
}

/// Who owns this agent's chats, for the Control Center overview.
struct SessionOwnerView: View {
    let presence: SessionPresence

    var body: some View {
        if let owner = presence.ownerLabel {
            VStack(alignment: .leading, spacing: 4) {
                Label(owner, systemImage: "person.badge.key").font(.callout)
                Text("Chats belong to the key that started them, so other devices and the web app can't see them.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
