import AppKit
import SwiftUI
import SharedCore

/// Closing the pane never changes provider execution or cancels pending controls.
struct WorkRoomView: View {
    let model: AgentConnectionModel
    let roomID: String
    let close: () -> Void
    @State private var confirmingStop = false
    private var room: WorkRoom? { model.workRooms.rooms.first { $0.id == roomID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Work Room").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(room?.invocations.last?.taskTitle ?? "Coding task").font(.title3.weight(.semibold))
                    if let room, let run = room.invocations.last {
                        Text(room.provider.displayName).font(.callout).foregroundStyle(.secondary)
                        WorkRoomStatusLabel(status: run.status, isConnected: model.workRooms.isConnected)
                    }
                }
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Close Work Room")
                    .accessibilityLabel("Close Work Room").accessibilityIdentifier("workroom.close")
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !model.workRooms.isConnected {
                        Label("Disconnected. Showing the last received task state. Reconnect in Chat to refresh.", systemImage: "wifi.slash")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let room {
                        ForEach(Array(room.invocations.enumerated()), id: \.element.id) { offset, run in
                            if room.invocations.count > 1 {
                                HStack {
                                    Text(offset == 0 ? "Initial task" : "Continuation \(offset)").font(.headline)
                                    Spacer()
                                    WorkRoomStatusLabel(status: run.status, isConnected: model.workRooms.isConnected)
                                }
                            }
                            WorkRoomRunView(model: model, run: run, isConnected: model.workRooms.isConnected)
                        }
                    } else {
                        ContentUnavailableView("Task unavailable", systemImage: "rectangle.stack",
                                               description: Text("This task is not in the current conversation. Return to Chat to choose another task."))
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if let run = room?.invocations.last {
                WorkRoomComposer(model: model, run: run)
            }
            HStack {
                if let run = room?.invocations.last, !run.status.isTerminal {
                    Button("Stop task", role: .destructive) { confirmingStop = true }
                        .disabled(!model.canControlWorkRoom(run))
                        .accessibilityIdentifier("workroom.stop")
                }
                Spacer()
                Button("Back to Chat", action: close).accessibilityIdentifier("workroom.back")
            }.padding(16)
            .confirmationDialog("Stop this task?", isPresented: $confirmingStop, titleVisibility: .visible) {
                if let run = room?.invocations.last {
                    Button("Stop task", role: .destructive) { Task { await model.stopWorkRoom(run) } }
                }
            } message: { Text("The agent will be asked to stop this task. Closing Work Room alone does not stop it.") }
        }
        .background(.background)
        .accessibilityIdentifier("workroom.panel")
    }
}

private struct WorkRoomRunView: View {
    let model: AgentConnectionModel
    let run: WorkRoomInvocation
    let isConnected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let approval = run.approvalToReview {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Approval requested", systemImage: "hand.raised").font(.headline)
                    Text(approval.action).fontWeight(.medium)
                    Text(approval.scopeDescription).font(.callout)
                    Text(approval.reason).font(.callout).foregroundStyle(.secondary)
                    if !approval.files.isEmpty { Text(approval.files.joined(separator: ", ")).font(.caption.monospaced()).textSelection(.enabled) }
                    if model.submittedWorkRoomApprovals.contains(approval.id) {
                        Text("Decision sent. Waiting for task update…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack {
                            if approval.allowOnce {
                                Button("Allow once") { Task { await model.respondToWorkRoom(run, decision: .allowOnce) } }
                                    .accessibilityIdentifier("workroom.approveOnce")
                            }
                            if approval.allowSession {
                                Button("Allow for session") { Task { await model.respondToWorkRoom(run, decision: .allowSession) } }
                            }
                            Button("Reject", role: .destructive) { Task { await model.respondToWorkRoom(run, decision: .reject) } }
                        }.disabled(!model.canControlWorkRoom(run))
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            if let summary = run.status.isTerminal ? (run.resultSummary ?? run.errorSummary) : run.currentSummary {
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            if !run.messages.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Conversation").font(.headline)
                    ForEach(run.messages) { message in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message.role == .user ? "YOU" : run.provider.displayName.uppercased())
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            if message.role == .assistant { MarkdownMessageView(text: message.text) }
                            else { Text(message.text).textSelection(.enabled) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if let artifact = run.artifact { WorkRoomPreview(artifact: artifact) }
            if let latest = run.activities.last {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Activity").font(.headline)
                    WorkRoomActivityView(activity: latest, canAnimate: isConnected && run.status == .running)
                    if run.activities.count > 1 {
                        DisclosureGroup("Earlier activity") {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(run.activities.dropLast())) { activity in
                                    WorkRoomActivityView(activity: activity, canAnimate: false)
                                }
                            }.padding(.top, 12)
                        }.font(.callout)
                    }
                }
            }
            if run.messages.isEmpty && run.activities.isEmpty && run.artifact == nil && run.approvalToReview == nil {
                Text("Task updates will appear here when the agent sends them.").font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkRoomComposer: View {
    @Bindable var model: AgentConnectionModel
    let run: WorkRoomInvocation
    private var draft: Binding<String> {
        Binding(get: { model.workRoomDrafts[run.id] ?? "" }, set: { model.workRoomDrafts[run.id] = $0 })
    }
    private var canSend: Bool {
        let text = draft.wrappedValue
        return model.canControlWorkRoom(run) &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            text.utf16.count <= 12_000
    }

    private func send() {
        guard canSend else { return }
        Task { await model.sendWorkRoomMessage(run) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.workRoomErrors[run.id] {
                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
            } else if let notice = model.workRoomNotices[run.id] {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            if !model.workRooms.isConnected {
                Text("Reconnect in Chat to send messages or decisions.").font(.caption).foregroundStyle(.secondary)
            } else if run.stateRevision == nil {
                Text("This agent does not provide the task version needed for controls.").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom) {
                TextField("Message this task…", text: draft, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder)
                    .onSubmit { send() }
                    .accessibilityIdentifier("workroom.message")
                Button {
                    send()
                } label: {
                    if model.workRoomPending.contains(run.id) { ProgressView().controlSize(.small) }
                    else { Text("Send") }
                }
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("workroom.send")
            }
            Text("Messages go directly to \(run.provider.displayName). Return to send.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16)
    }
}

private struct WorkRoomActivityView: View {
    let activity: WorkRoomActivity
    let canAnimate: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if activity.status == .running && canAnimate { ProgressView().controlSize(.small) }
            else {
                Image(systemName: activity.status == .completed ? "checkmark.circle" : activity.status == .failed ? "exclamationmark.circle" : "clock")
                    .foregroundStyle(activity.status == .completed ? Color.green : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(activity.title).font(.callout.weight(.medium))
                Text(activity.summary).font(.callout).foregroundStyle(.secondary)
                if !activity.files.isEmpty { Text(activity.files.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }.textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkRoomPreview: View {
    let artifact: WorkRoomArtifact
    private var image: NSImage? {
        guard let comma = artifact.thumbnailDataURL.firstIndex(of: ","),
              let bytes = Data(base64Encoded: String(artifact.thumbnailDataURL[artifact.thumbnailDataURL.index(after: comma)...])) else { return nil }
        return NSImage(data: bytes)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Current preview").font(.headline)
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 360)
                    .accessibilityLabel(artifact.alt)
            } else {
                Label("Preview could not be displayed.", systemImage: "photo").font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
#Preview("Work Room") {
    let model = AgentConnectionModel()
    model.updateWorkRooms(WorkRoomPreviewData.index())
    return WorkRoomView(model: model, roomID: "codex:preview-run", close: {})
        .frame(width: 460, height: 760)
}

#Preview("Work Room approval") {
    let model = AgentConnectionModel()
    model.updateWorkRooms(WorkRoomPreviewData.index(status: .awaitingApproval))
    return WorkRoomView(model: model, roomID: "codex:preview-run", close: {})
        .frame(width: 460, height: 760)
}

#endif
