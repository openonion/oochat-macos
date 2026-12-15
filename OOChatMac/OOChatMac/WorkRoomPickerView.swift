import SwiftUI
import SharedCore

/// A fixed-header entry point, independent of the chat's scroll position.
struct WorkRoomPickerView: View {
    let rooms: [WorkRoom]
    let isConnected: Bool
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Work Rooms").font(.headline).padding(16)
            Divider()
            if rooms.isEmpty {
                ContentUnavailableView("No Work Rooms yet", systemImage: "rectangle.stack",
                                       description: Text("Coding tasks appear here when your agent starts one."))
            } else {
                List {
                    ForEach(Array(rooms.reversed())) { room in
                        if let run = room.invocations.last {
                            Button { open(room.id) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(run.taskTitle ?? "Coding task").font(.headline).lineLimit(2)
                                    Text(room.provider.displayName).font(.caption).foregroundStyle(.secondary)
                                    WorkRoomStatusLabel(status: run.status, isConnected: isConnected)
                                }
                                .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("workroom.reopen.\(room.id)")
                        }
                    }
                }.listStyle(.inset)
            }
        }
    }
}

#if DEBUG
#Preview("Work Room picker") {
    WorkRoomPickerView(rooms: WorkRoomPreviewData.index().rooms, isConnected: true, open: { _ in })
        .frame(width: 360, height: 380)
}
#endif
