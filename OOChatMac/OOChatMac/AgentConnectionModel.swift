import Foundation
import Observation
import SharedCore

struct ChatMessage: Identifiable {
    var id = UUID()
    let isUser: Bool
    var text: String
    var failed = false
}

extension ChatMessage {
    init(_ stored: StoredMessage) {
        self.init(id: stored.id, isUser: stored.isUser,
                  text: stored.text, failed: stored.failed)
    }
    var stored: StoredMessage {
        StoredMessage(id: id, isUser: isUser, text: text, failed: failed)
    }
}

@MainActor
@Observable
final class AgentConnectionModel: Identifiable {
    let id: UUID
    var agentAddress = ""
    var draft = ""
    var attachments: [AgentFile] = []
    var balance : Double?
    private(set) var skillsDicts: SharedCore.JSONValue?
    private(set) var name = "Agent"
    private(set) var state: AgentSession.State = .disconnected
    private(set) var errorMessage: String?
    private(set) var needsInviteCode = false
    private(set) var messages: [ChatMessage] = [] { didSet { saveConversation() } }
    private(set) var recentActivity: [String] = []
    private(set) var controlCenterHTML: String?
    private(set) var progress = AgentRunProgress()
    private(set) var workRooms = WorkRoomIndex()
    var workRoomDrafts: [String: String] = [:]
    private(set) var workRoomPending: Set<String> = []
    private(set) var workRoomNotices: [String: String] = [:]
    private(set) var workRoomErrors: [String: String] = [:]
    private(set) var submittedWorkRoomApprovals: Set<String> = []
    private(set) var sending = false
    private(set) var pendingApproval: ApprovalRequest?
    private(set) var respondingToApproval = false
    private(set) var history = SessionIndex() { didSet { saveConversation() } }
    private(set) var hiddenSessionIDs: Set<String> = [] { didSet { saveConversation() } }
    private(set) var deletedSessionIDs: Set<String> = []
    private(set) var loadingHistory = false
    private(set) var historyError: String?
    private(set) var loadingTranscript = false
    private(set) var route: AgentEndpoint.Route?
    private(set) var ownerAddress: String?
    @ObservationIgnored private var session: AgentSession?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var restoringConversation = true
    private var savedSessionID: String? {
        didSet { saveConversation() }
    }
    private static let conversations = ConversationStore.standard(appFolder: "OOChatMac")

    init(id: UUID = UUID(), agentAddress: String = "", name: String = "Agent") {
        self.id = id
        self.agentAddress = agentAddress
        self.name = name
        let saved = Self.conversations.load(agentID: id)
        savedSessionID = saved.sessionID
        messages = saved.messages.map(ChatMessage.init)
        history = saved.history ?? SessionIndex()
        hiddenSessionIDs = saved.hiddenSessionIDs ?? []
        deletedSessionIDs = saved.deletedSessionIDs ?? []
        restoringConversation = false
    }

    var currentSessionID: String? { savedSessionID }
    var presence: SessionPresence {
        SessionPresence(state: state, awaitingApproval: pendingApproval != nil,
                        route: route, ownerAddress: ownerAddress)
    }

    var savedRecord: SavedAgent {
        SavedAgent(id: id, address: agentAddress, name: name)
    }

    var shortAddress: String {
        guard agentAddress.count > 16 else { return agentAddress }
        return "\(agentAddress.prefix(8))…\(agentAddress.suffix(6))"
    }
    var statusText: String {
        switch state {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .awaitingOnboarding: "Verification needed"
        case .connected: "Connected"
        case .working: "Working"
        }
    }
    var canSend: Bool {
        state == .connected && !sending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    func connect() async {
        guard state == .disconnected else { return }
        if session != nil { await disconnect() }
        let token = UUID()
        generation = token
        errorMessage = nil
        needsInviteCode = false
        state = .connecting
        do {
            let identity = try KeychainIdentityStore.macClient.loadOrCreate()
            ownerAddress = identity.address
            agentAddress = agentAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            let agent = try AgentSession(address: agentAddress, signer: identity)
            session = agent
            eventTask = Task { [weak self] in
                for await event in agent.events {
                    guard !Task.isCancelled, let self, self.generation == token else { break }
                    let rooms = await agent.workRooms
                    guard !Task.isCancelled, self.generation == token else { break }
                    self.updateWorkRooms(rooms)
                    self.handle(event)
                }
            }
            _ = try await agent.connect(sessionID: savedSessionID)
        } catch {
            guard generation == token else { return }
            eventTask?.cancel(); eventTask = nil
            let failed = session; session = nil
            state = .disconnected
            workRooms.markDisconnected()
            needsInviteCode = false
            errorMessage = userFacingMessage(for: error)
            await failed?.disconnect()
        }
    }

    func handle(_ event: AgentSession.Event) {
        switch event {
        case .stateChanged(let value):
            state = value
            if value == .connected || value == .working {
                needsInviteCode = false
                errorMessage = nil
            } else if value == .disconnected { needsInviteCode = false ; pendingApproval = nil }
        case .frame(let frame):
            if frame.type == "ERROR", let requestID = frame.fields["request_id"]?.stringValue,
               let run = workRooms.invocations.first(where: { $0.approvalToReview?.id == requestID }) {
                workRoomErrors[run.id] = frame.fields["message"]?.stringValue ?? "The approval is no longer available."
                workRoomNotices[run.id] = nil
                // A stale answer should be refreshed, not automatically resubmitted.
            }
            receiveProgress(frame)
            print(frame)
            if frame.type == "CONNECTED" {
                let requested = savedSessionID
                savedSessionID = frame.fields["session_id"]?.stringValue
                if let requested, requested != savedSessionID {
                    messages = []
                    errorMessage = "That chat couldn't be reopened, so a new one was started."
                }
                Task {
                    route = await session?.endpoint?.route
                    await refreshHistory()
                    await loadTranscriptIfEmpty()
                }
            }
            if let page = SessionSyncPage(frame: frame), frame.type == "SESSION_CHANGED" {
                history.apply(page)
            }
            if frame.type == "ONBOARD_REQUIRED" { needsInviteCode = true }
            if frame.type == "AGENT_PROFILE" {
                if let value = frame.fields["name"]?.stringValue { name = value }

                skillsDicts = frame.fields["skills"]
            }
            if frame.type == "DASHBOARD_SNAPSHOT" {
                controlCenterHTML = ControlCenterSnapshot.html(from: frame, keeping: controlCenterHTML)
            }

            let rawBalance = frame.fields["balance_usd"]
            let cleanedBalance = String(describing: rawBalance).replacingOccurrences(of: "Optional(SharedCore.JSONValue.number(", with: "").replacingOccurrences(of: "))", with: "")
            if let doubleBalance = Double(cleanedBalance) {
                balance = doubleBalance
            }
            if frame.type == "approval_needed" {
                if frame.fields["provider"] != nil || frame.fields["invocationId"] != nil {
                    // A provider decision must use its own correlated control API.
                    pendingApproval = nil
                } else if let request = ApprovalRequest(frame: frame) { pendingApproval = request }
            }

            if frame.type == "OUTPUT" || frame.type == "ERROR" { pendingApproval = nil }
            let label: String?
            switch frame.type {
            case "CONNECTED": label = "Connection verified"
            case "ONBOARD_SUCCESS": label = "Access granted"
            case "AGENT_PROFILE": label = "Agent profile received"
            case "DASHBOARD_SNAPSHOT": label = "Dashboard snapshot received"
            case "tool_call":
                let name = frame.fields["name"]? .stringValue
                    ?? frame.fields["tool"]? .stringValue
                    ?? "Tool"
                label = "Started: \(name)"
            case "tool_result":
                let name = frame.fields["name"]? .stringValue
                    ?? frame.fields["tool"]? .stringValue
                    ?? "Tool"

                let status = frame.fields["status"]? .stringValue ?? ""
                let failed = ["failed","error","not_found","interrupted"].contains(status)
                label = failed ? "Failed: \(name)" : "Completed: \(name)"

            case "OUTPUT": label = "Response completed"
            case "approval_needed": label = "Approval requested"
            default: label = nil
            }
            if let label {
                if frame.type == "tool_result"{
                    let name = frame.fields["name"]? .stringValue
                        ?? frame.fields["tool"]? .stringValue
                        ?? "Tool"
                    if let index = recentActivity.firstIndex(of: "Started: \(name)"){
                        recentActivity.remove(at: index)
                    }
                }
                recentActivity.insert(label, at: 0)
                recentActivity = Array(recentActivity.prefix(6))
            }
        case .failure(let message): progress.finish(interrupted: true); errorMessage = userFacingMessage(forRaw: message)
        }
    }

    func submitInviteCode(_ code: String) async {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { errorMessage = "Enter an invite code."; return }
        guard needsInviteCode, let agent = session else { return }
        let token = generation
        errorMessage = nil
        do { try await agent.submitInviteCode(code) }
        catch { if generation == token { errorMessage = userFacingMessage(for: error) } }
    }

    func send() async {
        guard canSend, let agent = session else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let filesToSend = attachments
        let token = generation
        let user = ChatMessage(isUser: true, text: text)
        messages.append(user)
        draft = ""
        attachments = []
        sending = true
        errorMessage = nil
        progress.begin()
        do {
            let result = try await agent.sendPrompt(text,files: filesToSend)
            guard generation == token else { return }
            messages.append(ChatMessage(isUser: false, text: result.text))
        } catch {
            guard generation == token else { return }
            if let index = messages.firstIndex(where: { $0.id == user.id }) { messages[index].failed = true }
            progress.finish(interrupted: true)
            errorMessage = "Message delivery interrupted. It was not automatically resent. \(userFacingMessage(for: error))"
            if draft.isEmpty { draft = text }
        }
        if generation == token { sending = false }
    }

    func respond(_ decision: ApprovalDecision) async {
        guard let request = pendingApproval, !respondingToApproval, let agent = session else { return }
        let token = generation
        respondingToApproval = true
        defer { respondingToApproval = false }
        do {
            try await agent.sendInteraction(decision.makeResponseFrame())
            guard generation == token else { return }
            messages.append(ChatMessage(isUser: true, text: Self.summary(of: decision, for: request)))
            if pendingApproval?.id == request.id { pendingApproval = nil }
        } catch {
            guard generation == token else { return }
            errorMessage = "Couldn't send your decision. \(error)"
        }
    }

    private static func summary(of decision: ApprovalDecision, for request: ApprovalRequest) -> String {
        switch decision {
        case .approve(.once):
            return "Approved \(request.tool) once"
        case .approve(.session):
            return "Approved \(request.tool) for this session"
        case .reject(.explain, _):
            return "Asked the agent to explain \(request.tool)"
        case .reject(_, let feedback):
            if let feedback, !feedback.isEmpty { return "Rejected \(request.tool): \(feedback)" }
            return "Rejected \(request.tool)"
        }
    }

    var historySessions: [SessionSummary] {
        history.sessions.filter { !deletedSessionIDs.contains($0.id) }
    }

    var visibleSessions: [SessionSummary] {
        historySessions.filter { !hiddenSessionIDs.contains($0.id) }
    }

    func setSessionHidden(_ sessionID: String, hidden: Bool) {
        guard !deletedSessionIDs.contains(sessionID) else { return }
        if hidden {
            hiddenSessionIDs.insert(sessionID)
        } else {
            hiddenSessionIDs.remove(sessionID)
        }
    }

    func deleteSessionLocally(_ id: String) async throws {
        var saved = StoredConversation(sessionID: savedSessionID, messages: messages.map(\.stored),
                                       history: history, hiddenSessionIDs: hiddenSessionIDs,
                                       deletedSessionIDs: deletedSessionIDs)
        saved.deleteSessionLocally(id)
        try Self.conversations.save(saved, agentID: self.id)
        let deletingCurrent = savedSessionID == id
        deletedSessionIDs = saved.deletedSessionIDs ?? []
        hiddenSessionIDs = saved.hiddenSessionIDs ?? []
        history = saved.history ?? SessionIndex()
        if deletingCurrent {
            messages = []
            savedSessionID = nil
            draft = ""
            attachments = []
            loadingTranscript = false
            await disconnect()
        }
    }

    /// Starts a fresh chat. The current one stays in Chat History.
    func startNewChat() async {
        await switchSession(to: nil)
    }

    /// Reopens a past chat from Chat History and loads its messages.
    func openSession(_ id: String) async {
        guard id != savedSessionID, !deletedSessionIDs.contains(id) else { return }
        await switchSession(to: id)
    }

    private func switchSession(to id: String?) async {
        await disconnect()
        if let id, deletedSessionIDs.contains(id) { return }
        savedSessionID = id
        messages = []
        await connect()
    }

    /// Fills an empty chat with the agent's saved transcript, e.g. after
    /// reopening a past chat. A brand-new session has none yet.
    private func loadTranscriptIfEmpty() async {
        guard messages.isEmpty, let agent = session, let id = savedSessionID,
              await agent.supportsSessionSync else { return }
        let token = generation
        loadingTranscript = true
        defer { loadingTranscript = false }
        guard let transcript = try? await agent.fetchTranscript(sessionID: id),
              generation == token, messages.isEmpty else { return }
        messages = transcript.map { ChatMessage(isUser: $0.isUser, text: $0.text) }
    }

    /// Loads the chat history list, then asks the agent to push changes to it.
    func refreshHistory() async {
        guard let agent = session, !loadingHistory else { return }
        guard await agent.supportsSessionSync else {
            historyError = "This agent doesn't share chat history."
            return
        }
        let token = generation
        loadingHistory = true
        defer { loadingHistory = false }
        do {
            let page = try await agent.syncSessions(cursor: history.cursor)
            guard generation == token else { return }
            history.apply(page)
            historyError = nil
            if let cursor = history.cursor { try? await agent.watchSessions(cursor: cursor) }
        } catch {
            guard generation == token else { return }
            historyError = "Couldn't load past chats. \(userFacingMessage(for: error))"
        }
    }

    func updateWorkRooms(_ snapshot: WorkRoomIndex) {
        for run in snapshot.invocations {
            if let previous = workRooms.invocation(id: run.id),
               previous.stateRevision != run.stateRevision || previous.status != run.status {
                workRoomNotices[run.id] = nil
            }
        }
        workRooms = snapshot
        submittedWorkRoomApprovals.formIntersection(Set(snapshot.invocations.compactMap { $0.approvalToReview?.id }))
    }

    func canControlWorkRoom(_ run: WorkRoomInvocation) -> Bool {
        (state == .connected || state == .working) && workRooms.isConnected &&
        run.stateRevision != nil && workRooms.invocation(id: run.id)?.stateRevision == run.stateRevision &&
        !workRoomPending.contains(run.id)
    }

    func sendWorkRoomMessage(_ run: WorkRoomInvocation) async {
        guard canControlWorkRoom(run), let revision = run.stateRevision, let agent = session else { return }
        let draft = workRoomDrafts[run.id] ?? ""
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let token = generation
        workRoomPending.insert(run.id)
        workRoomErrors[run.id] = nil; workRoomNotices[run.id] = nil
        do {
            _ = try await agent.sendWorkRoomMessage(invocationID: run.id, text: draft, stateRevision: revision)
            guard generation == token else { return }
            if workRoomDrafts[run.id] == draft { workRoomDrafts[run.id] = "" }
            workRoomNotices[run.id] = "Message accepted by the task."
        } catch {
            guard generation == token else { return }
            workRoomErrors[run.id] = "Message not confirmed. Your draft is saved here. " + userFacingMessage(for: error)
        }
        if generation == token { workRoomPending.remove(run.id) }
    }

    func stopWorkRoom(_ run: WorkRoomInvocation) async {
        guard canControlWorkRoom(run), !run.status.isTerminal,
              let revision = run.stateRevision, let agent = session else { return }
        let token = generation
        workRoomPending.insert(run.id)
        workRoomErrors[run.id] = nil; workRoomNotices[run.id] = nil
        do {
            _ = try await agent.stopWorkRoom(invocationID: run.id, stateRevision: revision)
            guard generation == token else { return }
            workRoomNotices[run.id] = "Stop accepted. Waiting for the task to finish stopping."
        } catch {
            guard generation == token else { return }
            workRoomErrors[run.id] = "Stop not confirmed. " + userFacingMessage(for: error)
        }
        if generation == token { workRoomPending.remove(run.id) }
    }

    func respondToWorkRoom(_ run: WorkRoomInvocation, decision: WorkRoomApprovalDecision) async {
        guard canControlWorkRoom(run), let revision = run.stateRevision,
              let approval = run.approvalToReview, !submittedWorkRoomApprovals.contains(approval.id),
              let agent = session else { return }
        let token = generation
        workRoomPending.insert(run.id)
        workRoomErrors[run.id] = nil; workRoomNotices[run.id] = nil
        do {
            try await agent.respondToWorkRoomApproval(invocationID: run.id, approvalID: approval.id,
                                                     stateRevision: revision, decision: decision)
            guard generation == token else { return }
            if workRooms.invocation(id: run.id)?.approvalToReview?.id == approval.id {
                submittedWorkRoomApprovals.insert(approval.id)
            }
            workRoomNotices[run.id] = "Decision sent. Waiting for the agent's task update."
        } catch {
            guard generation == token else { return }
            workRoomErrors[run.id] = "Decision could not be sent. " + userFacingMessage(for: error)
        }
        if generation == token { workRoomPending.remove(run.id) }
    }

    func receiveProgress(_ frame: AgentFrame) {
        // Native provider events belong in Work Room, not the outer activity feed.
        if frame.fields["provider"] != nil && frame.fields["invocationId"] != nil { return }
        if frame.type == "CONNECTED", frame.fields["status"] == .string("running") {
            progress.begin()
        }
        progress.consume(frame)
    }

    private func saveConversation() {
        guard !restoringConversation else { return }
        let conversation = StoredConversation(sessionID: savedSessionID,
                                              messages: messages.map(\.stored),
                                              history: history, hiddenSessionIDs: hiddenSessionIDs,
                                              deletedSessionIDs: deletedSessionIDs)
        try? Self.conversations.save(conversation, agentID: id)
    }

    /// Disconnects and deletes the saved chat. Used when the agent is removed.
    func disconnectAndForget() async {
        await disconnect()
        Self.conversations.delete(agentID: id)
    }

    func disconnect() async {
        workRooms.markDisconnected()
        progress.finish(interrupted: true)
        generation = UUID()
        workRoomPending.removeAll()
        submittedWorkRoomApprovals.removeAll()
        let agent = session; session = nil
        eventTask?.cancel(); eventTask = nil
        state = .disconnected
        needsInviteCode = false
        pendingApproval = nil
        if sending, let index = messages.lastIndex(where: { $0.isUser }) { messages[index].failed = true }
        sending = false
        errorMessage = nil
        await agent?.disconnect()
    }

    deinit {
        eventTask?.cancel()
        let agent = session
        Task { await agent?.disconnect() }
    }
}

/// Turns an error into a short message a user can understand,
/// instead of showing raw Swift error text like `invalidAddress`.
func userFacingMessage(for error: any Error) -> String {
    if let error = error as? AgentSessionError {
        switch error {
        case .invalidAddress:
            return "This address isn't valid. Agent addresses start with 0x."
        case .busy:
            return "The agent is busy with another request. Please try again in a moment."
        case .disconnected:
            return "The connection to the agent was lost."
        case .timeout:
            return "The agent took too long to respond. Please try again."
        case .invalidFrame, .unsupportedProtocol:
            return "The agent sent a response this app can't read."
        case .server(let message, _):
            if message == "Agent error" {
                return "Couldn't reach this agent. Check the address and make sure the agent is running."
            }
            return message
        case .keychain:
            return "Couldn't access your saved keys in Keychain."
        }
    }
    if let error = error as? URLError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return "You're offline. Check your internet connection and try again."
        case .timedOut:
            return "The connection timed out. Please try again."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "Couldn't reach the server. Please try again later."
        default:
            break
        }
    }
    return error.localizedDescription
}

/// SharedCore reports some errors as text made with `String(describing: error)`
/// (e.g. errors during a chat). This turns that text back into a friendly message.
/// Note: this relies on the text format. If error names in SharedCore change,
/// unmatched text falls back to a generic message instead of showing raw text.
func userFacingMessage(forRaw raw: String) -> String {
    let simple: [String: AgentSessionError] = [
        "invalidAddress": .invalidAddress,
        "busy": .busy,
        "disconnected": .disconnected,
        "timeout": .timeout,
        "invalidFrame": .invalidFrame,
        "unsupportedProtocol": .unsupportedProtocol,
    ]
    if let error = simple[raw] { return userFacingMessage(for: error) }

    // e.g. server(message: "Agent error", code: nil)
    if raw.hasPrefix("server(message: \""),
       let start = raw.range(of: "message: \""),
       let end = raw.range(of: "\", code:", range: start.upperBound..<raw.endIndex) {
        let message = String(raw[start.upperBound..<end.lowerBound])
        return userFacingMessage(for: AgentSessionError.server(message: message, code: nil))
    }

    if raw.hasPrefix("keychain(") { return userFacingMessage(for: AgentSessionError.keychain(0)) }

    // e.g. Error Domain=NSURLErrorDomain Code=-1009 "The Internet connection appears to be offline."
    if raw.contains("NSURLErrorDomain") {
        if raw.contains("Code=-1009") || raw.contains("Code=-1005") {
            return userFacingMessage(for: URLError(.notConnectedToInternet))
        }
        if raw.contains("Code=-1001") { return userFacingMessage(for: URLError(.timedOut)) }
        return userFacingMessage(for: URLError(.cannotConnectToHost))
    }

    return "Something went wrong. Please try again."
}
