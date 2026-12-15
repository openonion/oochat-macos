import SwiftUI
import AppKit
import SharedCore
import UniformTypeIdentifiers

struct ChatView: View {
    let model: AgentConnectionModel?
    let addAgent: () -> Void
    var openWorkRoom: (String) -> Void = { _ in }

    var body: some View {
        if let model {
            ConversationView(model: model, openWorkRoom: openWorkRoom)
        } else {
            VStack(spacing: 18) {
                Image("onion-svgrepo-com").resizable().scaledToFit().frame(width: 80, height: 80)
                Text("Talk to any agent.").font(.custom(OOChatStyle.titleFont, size: 40))
                Text("Paste its address — the conversation starts live.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button(action: addAgent) { Label("Add agent", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 3.0))
            }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ConversationView: View {
    @Bindable var model: AgentConnectionModel
    let openWorkRoom: (String) -> Void
    @State private var verifying = false
    @State private var showingFilePicker = false
    @State private var connectionTask: Task<Void, Never>?
    @State private var showingHistory = false
    @State private var deletingChat = false
    @State private var deletionError: String?
    @State private var showingWorkRooms = false

    private func confirmLocalDeletion(_ session: SessionSummary) {
        let alert = NSAlert()
        alert.messageText = "Delete chat from this device?"
        alert.informativeText = "\(session.title.isEmpty ? "Untitled chat" : session.title) will be removed from this device and cannot be restored here."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete from this device")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let agent = model
        deletingChat = true
        Task { @MainActor in
            defer { deletingChat = false }
            do {
                try await agent.deleteSessionLocally(session.id)
            } catch {
                deletionError = "The chat was not deleted. Please try again. \(error.localizedDescription)"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chat").font(.system(size: 26, weight: .medium, design: .serif))
                    SessionPresenceView(presence: model.presence, statusText: model.statusText)
                }
                Spacer()

                Button { showingWorkRooms.toggle() } label: {
                    HStack(spacing: 5) {
                        Label("Work Rooms", systemImage: "rectangle.stack")
                        if !model.workRooms.rooms.isEmpty {
                            Text("\(model.workRooms.rooms.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .help("Reopen a coding task")
                .accessibilityIdentifier("workroom.picker")
                .popover(isPresented: $showingWorkRooms, arrowEdge: .bottom) {
                    WorkRoomPickerView(rooms: model.workRooms.rooms, isConnected: model.workRooms.isConnected) { id in
                        showingWorkRooms = false
                        openWorkRoom(id)
                    }
                    .frame(width: 360, height: 380)
                }

                Button { Task { await model.startNewChat() } } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                }
                .help("Start a new chat with this agent")
                .disabled(model.messages.isEmpty || model.state == .working)

                Button { showingHistory = true } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .help("Past chats with this agent")
                .popover(isPresented: $showingHistory, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("History").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .center)
                        ChatHistoryView(sessions: model.historySessions,
                                        hiddenSessionIDs: model.hiddenSessionIDs,
                                        setHidden: { model.setSessionHidden($0, hidden: $1) },
                                        delete: { session in
                                            showingHistory = false
                                            confirmLocalDeletion(session)
                                        },
                                        currentSessionID: model.currentSessionID,
                                        isLoading: model.loadingHistory,
                                        message: model.historyError,
                                        refresh: { await model.refreshHistory() },
                                        open: { session in
                                            showingHistory = false
                                            Task { await model.openSession(session.id) }
                                        })
                    }
                    .padding(16)
                    .frame(width: 360, height: 440)
                }
                if model.state == .disconnected {
                    Button("Reconnect") { connectionTask = Task { await model.connect() } }
                } else {
                    Button("Disconnect") { Task { await model.disconnect() } }
                        .foregroundStyle(.secondary)
                }
            }.padding(24)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if model.messages.isEmpty && model.loadingTranscript {
                            ProgressView("Loading chat…").frame(maxWidth: .infinity)
                        } else if model.messages.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Start a conversation").font(.headline).foregroundStyle(OOChatStyle.green)
                                Text("Ask a question or describe what you want to work on.").foregroundStyle(.secondary)
                            }
                            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(OOChatStyle.paleGreen, in: RoundedRectangle(cornerRadius: 8))
                            DisclosureGroup{
                                if let skills = model.skillsDicts {
                                    Text(String(describing: skills).replacingOccurrences(of: "),", with: "\n").replacingOccurrences(of: #""description": SharedCore.JSONValue.string("#, with: "").replacingOccurrences(of: #""name": SharedCore.JSONValue.string("#, with: "").replacingOccurrences(of: #""location": SharedCore.JSONValue.string("builtin""#, with: "").replacingOccurrences(of: #"SharedCore.JSONValue.object("#, with: "").replacingOccurrences(of: #"["#, with: "").replacingOccurrences(of: #")]"#, with: "\n").replacingOccurrences(of: #"array("#, with: "").replacingOccurrences(of: #")"#, with: ""))
                                }
                            }label:{
                                Text("Available Skills").font(.headline)
                            }
                        }
                        ForEach(model.messages) { message in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(message.isUser ? "YOU" : model.name.uppercased())
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Group {
                                    if message.isUser {
                                        Text(message.text).textSelection(.enabled)
                                    } else {
                                        MarkdownMessageView(text: message.text)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                if message.failed {
                                    Label("Delivery interrupted", systemImage: "exclamationmark.circle")
                                        .font(.caption).foregroundStyle(.red)
                                }
                            }
                            .padding(16)
                            .background(message.isUser ? OOChatStyle.paleGreen : Color.gray.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .id(message.id)
                        }
                        ForEach(model.workRooms.rooms) { room in
                            WorkRoomCard(room: room, isConnected: model.workRooms.isConnected) {
                                openWorkRoom(room.id)
                            }
                        }
                        RunProgressView(progress: model.progress, excludedActionIDs: Set(model.workRooms.invocations.map { "tool:\($0.parentToolCallID)" }))
                        if let request = model.pendingApproval {
                               ApprovalCardView(
                                   request: request,
                                   isResponding: model.respondingToApproval
                               ) { decision in
                                   Task { await model.respond(decision) }
                               }
                               .id(request.id)
                           }
                        if model.sending || model.state == .working {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text(model.progress.isActive ? model.progress.phase : "Agent is working…").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(24)
                }
                .onChange(of: model.progress) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: model.workRooms.rooms.map(\.id)) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: model.messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: model.pendingApproval?.id) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            if let error = model.errorMessage {
                ErrorBanner(
                    message: error,
                    actionTitle: model.state == .disconnected ? "Reconnect" : nil,
                    action: model.state == .disconnected ? { connectionTask = Task { await model.connect() } } : nil
                )
                .padding(.horizontal, 24).padding(.top, 8)
            }
            if !model.attachments.isEmpty{
                VStack(alignment: .leading, spacing: 8){
                    ForEach(Array(model.attachments.enumerated()), id: \.offset){ index,file in HStack(spacing: 8){
                        Image(systemName: "doc")
                            .foregroundStyle(.secondary)
                        Text(file.name)
                            .lineLimit(1)
                        Spacer()
                        Button{
                            model.attachments.remove(at: index)
                        }label:{
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .help("Remove Attachment")
                    }}
                }
                .padding(.horizontal,14)
            }
            HStack(alignment: .bottom, spacing: 12) {
                Button{
                    showingFilePicker = true
                } label:{
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.plain)
                .help("Attach Files")
                TextField("Message to your agent…", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...6)
                    .onSubmit {
                        guard model.canSend else{return}
                        Task{
                            await model.send()
                        }
                    }
                Button { Task { await model.send() } } label: {
                    Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 8, height: 12)
                }
                .buttonStyle(.borderedProminent).disabled(!model.canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send message (⌘Return)")
            }
            .padding(14)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
            .padding(24)
        }
        .disabled(deletingChat)
        .alert("Couldn't delete chat", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK") { deletionError = nil }
        } message: {
            Text(deletionError ?? "")
        }
        .onAppear { verifying = model.needsInviteCode }
        .onChange(of: model.id) { _, _ in verifying = model.needsInviteCode; showingWorkRooms = false }
        .onChange(of: model.needsInviteCode) { _, needed in verifying = needed }
        .sheet(isPresented: $verifying) {
            VStack(alignment: .leading, spacing: 20) {
                InviteCodeView(model: model)
                Button("Cancel") { connectionTask?.cancel(); Task { await model.disconnect() }; verifying = false }
            }.padding(28).frame(width: 420).interactiveDismissDisabled()
        }
        .fileImporter(isPresented: $showingFilePicker,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: true){
            result in switch result{
            case .success(let urls):
                for url in urls{
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer{
                        if hasAccess{
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    do{
                        let data = try Data(contentsOf: url)
                        let mimeType = "application/octet-stream"
                        let dataURL = "data:\(mimeType);base64,\(data.base64EncodedString())"
                        let attachment = AgentFile(name: url.lastPathComponent,dataURL: dataURL)
                        model.attachments.append(attachment)
                    } catch{
                        print("Failed to read file:",error)
                    }
                }
            case .failure(let error):
                print("File Selection Failed:",error)
            }
        }
    }
}
