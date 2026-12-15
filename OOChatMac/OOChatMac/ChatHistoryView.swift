import SwiftUI
import SharedCore

/// Past chats with one agent, newest first.
struct ChatHistoryView: View {
    let sessions: [SessionSummary]
    let hiddenSessionIDs: Set<String>
    let setHidden: (String, Bool) -> Void
    let delete: (SessionSummary) -> Void
    @State private var showingHidden = false
    let currentSessionID: String?
    let isLoading: Bool
    /// Shown instead of the list, e.g. when loading failed.
    let message: String?
    let refresh: () async -> Void
    let open: (SessionSummary) -> Void

    private var displayedSessions: [SessionSummary] {
        sessions.filter { hiddenSessionIDs.contains($0.id) == showingHidden }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Chats", selection: $showingHidden) {
                Text("Chats").tag(false)
                Text("Hidden").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)
            Text("Hidden chats are saved on this device.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.bottom, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let message {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    }
                    ForEach(displayedSessions) { session in
                        let isCurrent = session.id == currentSessionID
                        HStack {
                            if isCurrent {
                                ChatHistoryRow(session: session, isCurrent: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Button { open(session) } label: {
                                    ChatHistoryRow(session: session, isCurrent: false)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this chat")
                            }
                            Button {
                                setHidden(session.id, !showingHidden)
                            } label: {
                                Label(showingHidden ? "Restore" : "Hide",
                                      systemImage: showingHidden ? "eye" : "eye.slash")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("\(showingHidden ? "Restore" : "Hide") \(session.title.isEmpty ? "Untitled chat" : session.title)")
                            Button(role: .destructive) {
                                delete(session)
                            } label: {
                                Label("Delete from this device", systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(session.title.isEmpty ? "Untitled chat" : session.title) from this device")
                            .help("Delete from this device")
                        }
                        .accessibilityElement(children: .contain)

                    }
                }
                .padding(.horizontal)
            }
            .overlay(alignment: .top) {
                if displayedSessions.isEmpty && message == nil {
                    if isLoading {
                        ProgressView("Loading past chats…")
                            .padding(.top, 44)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: showingHidden ? "eye.slash" : "clock")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 4)
                            Text(showingHidden ? "No hidden chats" : "No past chats")
                                .font(.headline)
                            Text(showingHidden
                                 ? "Chats you hide will appear here."
                                 : "Your conversations will appear here.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 44)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .task { await refresh() }
            .refreshable { await refresh() }
        }
    }
}

/// One past chat: title, preview, and status with how long ago.
struct ChatHistoryRow: View {
    let session: SessionSummary
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(session.title.isEmpty ? "Untitled chat" : session.title)
                    .font(.headline).lineLimit(1)
                if isCurrent {
                    Text("Current").font(.caption.weight(.semibold)).foregroundStyle(.green)
                }
            }
            if !session.preview.isEmpty {
                Text(session.preview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        let activity = switch session.activity {
        case .idle: "Idle"
        case .running: "Running"
        case .waiting: "Waiting for you"
        }
        guard let date = session.updatedAt else { return activity }
        return "\(activity) · \(date.formatted(.relative(presentation: .named)))"
    }
}
