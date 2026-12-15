import SwiftUI
import SharedCore

struct WorkRoomCard: View {
    let room: WorkRoom
    let isConnected: Bool
    let open: () -> Void

    var body: some View {
        if let run = room.invocations.last {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(room.provider.displayName, systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    WorkRoomStatusLabel(status: run.status, isConnected: isConnected)
                }
                Text(run.taskTitle ?? "Coding task").font(.headline)
                if let summary = run.status.isTerminal ? (run.resultSummary ?? run.errorSummary) : run.currentSummary {
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
                Button("Open Work Room", action: open)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("workroom.open.\(room.id)")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(OOChatStyle.paleGreen, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        }
    }
}

struct WorkRoomStatusLabel: View {
    let status: WorkRoomStatus
    let isConnected: Bool
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(isConnected ? status.displayName : "Last known: \(status.displayName)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var color: Color {
        guard isConnected else { return .gray }
        switch status {
        case .completed: return .green
        case .failed, .awaitingApproval: return .orange
        case .cancelled: return .gray
        case .running, .starting: return .blue
        }
    }
}

extension WorkRoomStatus {
    var displayName: String {
        switch self {
        case .starting: "Starting"
        case .running: "Running"
        case .awaitingApproval: "Awaiting approval"
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}
