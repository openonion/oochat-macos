import Foundation
import Darwin

/// One agent conversation over a persistent socket. Subscribe to events before
/// connecting to handle onboarding and interactive requests during a prompt.
public actor AgentSession {
    public enum State: Sendable, Equatable {
        case disconnected, connecting, reconnecting, awaitingOnboarding, connected, working
    }
    public enum Event: Sendable {
        case stateChanged(State)
        case frame(AgentFrame)
        case failure(String)
    }

    /// Read-only native coding tasks, updated before their raw frame is emitted.
    /// Read with `await session.workRooms` when handling an existing `.frame` event.
    public private(set) var workRooms = WorkRoomIndex()

    public nonisolated let events: AsyncStream<Event>
    private let emitter: AsyncStream<Event>.Continuation
    private let explicitEndpoint: AgentEndpoint?
    private let discovery: AgentEndpointDiscovery
    public private(set) var endpoint: AgentEndpoint?
    private let address: String
    private let signer: any AgentSigner
    private let factory: WebSocketClient.Factory
    private let connectTimeout: Duration
    private let silenceTimeout: Duration
    private let reconnectPolicy: AgentReconnectPolicy
    private var connectionWanted = false
    private var authenticatedOnce = false
    private var recoveryTask: Task<Void, Never>?
    private var recoveryID: UUID?
    public private(set) var reconnectAttempt = 0
    public private(set) var state: State = .disconnected
    public private(set) var sessionID: String?
    /// Whether the agent agreed to Session Sync (chat history) on this connection.
    public private(set) var supportsSessionSync = false
    private var socket: WebSocketClient?
    private var epoch = UUID()
    private var reader: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var deadlineID: UUID?
    private var monitor: Task<Void, Never>?
    private var lastActivity = ContinuousClock.now
    private var connectWaiter: CheckedContinuation<AgentFrame, any Error>?
    private var inputWaiter: CheckedContinuation<AgentResult, any Error>?
    private var inputID: String?
    private struct ProviderRequest {
        let invocationID: String
        let revision: Int
        let ackType: String
        let continuation: CheckedContinuation<WorkRoomCommandReceipt, any Error>
        let timer: Task<Void, Never>
    }
    private var providerRequests: [String: ProviderRequest] = [:]
    private var answeredProviderApprovals: Set<String> = []
    private var requestWaiters: [String: CheckedContinuation<AgentFrame, any Error>] = [:]

    public init(address: String, endpoint: AgentEndpoint? = nil, signer: any AgentSigner,
                session: URLSession = .shared, connectTimeout: Duration = .seconds(30),
                silenceTimeout: Duration = .seconds(60),
                discovery: AgentEndpointDiscovery? = nil,
                reconnectPolicy: AgentReconnectPolicy = .default,
                socketFactory: WebSocketClient.Factory? = nil) throws {
        guard AgentAddress.isValid(address) else {
            throw AgentSessionError.invalidAddress
        }
        guard connectTimeout > .zero, silenceTimeout > .zero else { throw AgentSessionError.timeout }
        self.address = address
        self.explicitEndpoint = endpoint
        self.endpoint = endpoint
        self.discovery = try discovery ?? AgentEndpointDiscovery(session: session)
        self.signer = signer
        self.connectTimeout = connectTimeout
        self.silenceTimeout = silenceTimeout
        self.reconnectPolicy = reconnectPolicy
        self.factory = socketFactory ?? { session.webSocketTask(with: $0) }
        let stream = AsyncStream<Event>.makeStream()
        events = stream.stream
        emitter = stream.continuation
    }

    /// Explicitly reconnect with the returned session ID to resume a conversation.
    /// Pending prompts are never automatically resent.
    public func connect(sessionID: String? = nil) async throws -> AgentFrame {
        guard state == .disconnected else { throw AgentSessionError.busy }
        connectionWanted = true
        authenticatedOnce = false
        return try await openConnection(sessionID: sessionID, recovering: false)
    }

    private func openConnection(sessionID: String?, recovering: Bool) async throws -> AgentFrame {
        try Task.checkCancellation()
        let token = UUID()
        epoch = token
        if self.sessionID != sessionID { workRooms = WorkRoomIndex() }
        self.sessionID = sessionID
        setState(recovering ? .reconnecting : .connecting)
        let transport = WebSocketClient(factory: factory)
        let resolver = discovery
        let explicit = explicitEndpoint
        let target = address
        socket = transport
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connectWaiter = continuation
                reader = Task { [weak self] in
                    do {
                        let selected: AgentEndpoint
                        if let explicit { selected = explicit }
                        else { selected = try await resolver.resolve(address: target) }
                        try Task.checkCancellation()
                        guard await self?.selectEndpoint(selected, token: token) == true else { return }
                        try await transport.connect(to: selected.webSocketURL)
                        guard let frame = try await self?.connectFrame(token: token) else { return }
                        try await transport.send(frame)
                        await self?.startMonitor(token: token)
                        while !Task.isCancelled {
                            let frame: AgentFrame = try await transport.receive()
                            await self?.handle(frame, token: token)
                        }
                    } catch {
                        await self?.terminate(error, token: token, allowReconnect: true)
                    }
                }
            }
        } onCancel: {
            Task { await self.terminate(CancellationError(), token: token) }
        }
    }

    public func sendPrompt(_ prompt: String, images: [String] = [], files: [AgentFile] = []) async throws -> AgentResult {
        guard state == .connected, let transport = socket else {
            throw state == .working ? AgentSessionError.busy : AgentSessionError.disconnected
        }
        try Task.checkCancellation()
        let token = epoch
        let id = UUID().uuidString.lowercased()
        inputID = id
        var frame: [String: JSONValue] = ["type": .string("INPUT"), "input_id": .string(id), "prompt": .string(prompt)]
        if !images.isEmpty { frame["images"] = .array(images.map(JSONValue.string)) }
        if !files.isEmpty {
            frame["files"] = .array(files.map { .object(["name": .string($0.name), "data": .string($0.dataURL)]) })
        }
        route(&frame)
        setState(.working)
        let message = frame
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                inputWaiter = continuation
                Task { [weak self] in
                    do { try await transport.send(message) }
                    catch { await self?.terminate(error, token: token, allowReconnect: true) }
                }
            }
        } onCancel: {
            // Local cancellation closes the socket; it does not claim to stop
            // work already executing on the agent.
            Task { await self.cancelInput(id: id, token: token) }
        }
    }

    public func submitInviteCode(_ code: String) async throws {
        guard state == .awaitingOnboarding, let transport = socket else { throw AgentSessionError.disconnected }
        var frame = try AgentAuthentication.envelope(
            payload: AgentAuthentication.OnboardPayload(invite_code: code, timestamp: Self.timestamp), signer: signer)
        frame["type"] = .string("ONBOARD_SUBMIT")
        route(&frame)
        let token = epoch
        do { try await transport.send(frame) }
        catch { await terminate(error, token: token, allowReconnect: true); throw error }
    }

    /// Escape hatch for protocol interaction responses; does not sign arbitrary
    /// payloads or change their fields other than relay routing.
    public func sendInteraction(_ frame: AgentFrame) async throws {
        guard state == .connected || state == .working, let transport = socket else {
            throw AgentSessionError.disconnected
        }
        guard ["ASK_USER_RESPONSE", "APPROVAL_RESPONSE"].contains(frame.type) else {
            throw AgentSessionError.invalidFrame
        }
        var fields = frame.fields
        route(&fields)
        let token = epoch
        do { try await transport.send(fields) }
        catch { await terminate(error, token: token, allowReconnect: true); throw error }
    }

    /// Send to a particular native task. Clear the composer's draft only after
    /// this returns; a successful socket write is not delivery confirmation.
    public func sendWorkRoomMessage(invocationID: String, text: String,
                                   stateRevision: Int) async throws -> WorkRoomCommandReceipt {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content.utf16.count <= 12_000 else { throw AgentSessionError.invalidFrame }
        return try await providerCommand(type: "PROVIDER_INPUT", invocationID: invocationID,
                                         revision: stateRevision, text: content)
    }

    /// Requests a stop. Wait for a later lifecycle event before displaying cancelled.
    public func stopWorkRoom(invocationID: String, stateRevision: Int) async throws -> WorkRoomCommandReceipt {
        try await providerCommand(type: "PROVIDER_INTERRUPT", invocationID: invocationID,
                                  revision: stateRevision, text: nil)
    }

    /// The Host has no positive approval ACK. Return means sent only; subsequent
    /// lifecycle/error frames remain authoritative. Never approve an unknown boundary.
    public func respondToWorkRoomApproval(invocationID: String, approvalID: String,
                                         stateRevision: Int, decision: WorkRoomApprovalDecision) async throws {
        try Task.checkCancellation()
        let run = try controllableWorkRoom(invocationID, revision: stateRevision)
        guard let approval = run.approvalToReview, approval.id == approvalID,
              !answeredProviderApprovals.contains(approvalID), let transport = socket else {
            throw AgentSessionError.invalidFrame
        }
        let approved: Bool
        let scope: String
        switch decision {
        case .allowOnce:
            guard approval.allowOnce else { throw AgentSessionError.invalidFrame }
            approved = true; scope = "once"
        case .allowSession:
            guard approval.allowSession else { throw AgentSessionError.invalidFrame }
            approved = true; scope = "session"
        case .reject: approved = false; scope = "once"
        }
        let payload = AgentAuthentication.ProviderApprovalPayload(
            request_id: approvalID, approved: approved, scope: scope,
            mode: approved ? nil : "reject_hard", nonce: UUID().uuidString.lowercased(),
            timestamp: Self.timestamp, to: address)
        var frame = try AgentAuthentication.command(payload, signer: signer)
        route(&frame)
        answeredProviderApprovals.insert(approvalID)
        do { try await transport.send(frame) }
        catch { answeredProviderApprovals.remove(approvalID); throw error }
    }

    private func controllableWorkRoom(_ id: String, revision: Int) throws -> WorkRoomInvocation {
        guard state == .connected || state == .working, socket != nil, workRooms.isConnected else {
            throw AgentSessionError.disconnected
        }
        guard let run = workRooms.invocation(id: id), revision > 0, run.stateRevision == revision else {
            throw AgentSessionError.invalidFrame
        }
        return run
    }

    private func providerCommand(type: String, invocationID: String, revision: Int,
                                 text: String?) async throws -> WorkRoomCommandReceipt {
        try Task.checkCancellation()
        let run = try controllableWorkRoom(invocationID, revision: revision)
        if type == "PROVIDER_INTERRUPT", run.status.isTerminal { throw AgentSessionError.invalidFrame }
        guard !providerRequests.values.contains(where: { $0.invocationID == invocationID }) else {
            throw AgentSessionError.busy
        }
        guard let transport = socket else { throw AgentSessionError.disconnected }
        let id = Self.requestID()
        let payload = AgentAuthentication.ProviderCommandPayload(
            type: type, invocationId: invocationID, requestId: id, stateRevision: revision,
            text: text, nonce: UUID().uuidString.lowercased(), timestamp: Self.timestamp, to: address)
        var frame = try AgentAuthentication.command(payload, signer: signer)
        route(&frame)
        let outgoing = frame
        let timeout = connectTimeout
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timer = Task { [weak self] in
                    do { try await transport.send(outgoing) }
                    catch { await self?.finishProviderRequest(id, .failure(error)); return }
                    do { try await Task.sleep(for: timeout) } catch { return }
                    await self?.finishProviderRequest(id, .failure(AgentSessionError.timeout))
                }
                providerRequests[id] = ProviderRequest(invocationID: invocationID, revision: revision,
                    ackType: type + "_ACK", continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { await self.finishProviderRequest(id, .failure(CancellationError())) }
        }
    }

    private func finishProviderRequest(_ id: String, _ result: Result<WorkRoomCommandReceipt, any Error>) {
        guard let pending = providerRequests.removeValue(forKey: id) else { return }
        pending.timer.cancel()
        pending.continuation.resume(with: result)
    }

    /// Fetches past sessions. Pass the cursor from the last result to get only
    /// what changed since then; nil fetches the full list.
    public func syncSessions(cursor: String? = nil) async throws -> SessionSyncPage {
        do { return try await drainSessionSync(cursor: cursor) }
        catch AgentSessionError.server(_, let code)
                where cursor != nil && ["cursor_expired", "invalid_request"].contains(code) {
            // A saved cursor stops working when the agent compacts or resets its
            // store, so start again from the full list.
            return try await drainSessionSync(cursor: nil)
        }
    }

    /// Asks the agent to send SESSION_CHANGED frames (as `.frame` events) whenever
    /// the list changes after `cursor`. Closing the socket ends the watch.
    public func watchSessions(cursor: String) async throws {
        let payload = AgentAuthentication.SessionWatchPayload(
            request_id: Self.requestID(), cursor: cursor,
            nonce: UUID().uuidString.lowercased(), timestamp: Self.timestamp, to: address)
        let reply = try await request(AgentAuthentication.command(payload, signer: signer),
                                      id: payload.request_id)
        guard reply.type == "SESSION_WATCHED" else { throw AgentSessionError.invalidFrame }
    }

    /// Fetches the user and agent messages of a past session, oldest first.
    public func fetchTranscript(sessionID: String) async throws -> [TranscriptMessage] {
        var messages: [TranscriptMessage] = []
        var pageToken: String?
        for _ in 0..<50 {
            let payload = AgentAuthentication.SessionGetPayload(
                request_id: Self.requestID(), session_id: sessionID, page_token: pageToken,
                limit: 100, nonce: UUID().uuidString.lowercased(),
                timestamp: Self.timestamp, to: address)
            let reply = try await request(AgentAuthentication.command(payload, signer: signer),
                                          id: payload.request_id)
            guard reply.type == "SESSION_SNAPSHOT" else { throw AgentSessionError.invalidFrame }
            if case .array(let records) = reply.fields["records"] {
                messages += records.compactMap(TranscriptMessage.init(record:))
            }
            pageToken = reply.fields["next_page_token"]?.stringValue
            if pageToken == nil { return messages }
        }
        throw AgentSessionError.invalidFrame
    }

    private func drainSessionSync(cursor: String?) async throws -> SessionSyncPage {
        var page = SessionSyncPage(isSnapshot: cursor == nil)
        var pageToken: String?
        for _ in 0..<20 {
            let payload = AgentAuthentication.SessionSyncPayload(
                request_id: Self.requestID(), cursor: pageToken == nil ? cursor : nil,
                page_token: pageToken, limit: 50,
                nonce: UUID().uuidString.lowercased(), timestamp: Self.timestamp, to: address)
            let reply = try await request(AgentAuthentication.command(payload, signer: signer),
                                          id: payload.request_id)
            guard let part = SessionSyncPage(frame: reply), reply.type == "SESSION_SYNC_RESULT" else {
                throw AgentSessionError.invalidFrame
            }
            page.sessions += part.sessions
            page.removedIDs += part.removedIDs
            pageToken = reply.fields["next_page_token"]?.stringValue
            if pageToken == nil { page.cursor = part.cursor; return page }
        }
        throw AgentSessionError.invalidFrame
    }

    /// Sends a request and waits for the reply carrying the same `request_id`.
    private func request(_ frame: [String: JSONValue], id: String) async throws -> AgentFrame {
        guard supportsSessionSync else { throw AgentSessionError.unsupportedProtocol }
        guard state == .connected || state == .working, let transport = socket else {
            throw AgentSessionError.disconnected
        }
        var message = frame
        route(&message)
        let token = epoch
        let timeout = connectTimeout
        let outgoing = message
        return try await withCheckedThrowingContinuation { continuation in
            requestWaiters[id] = continuation
            Task { [weak self] in
                do { try await transport.send(outgoing) }
                catch { await self?.terminate(error, token: token, allowReconnect: true); return }
                try? await Task.sleep(for: timeout)
                await self?.finishRequest(id, with: .failure(AgentSessionError.timeout))
            }
        }
    }

    private func finishRequest(_ id: String, with result: Result<AgentFrame, any Error>) {
        requestWaiters.removeValue(forKey: id)?.resume(with: result)
    }

    private static func requestID() -> String { "req-\(UUID().uuidString.lowercased())" }

    public func disconnect() async {
        connectionWanted = false
        stopRecovery()
        await terminate(AgentSessionError.disconnected, token: epoch, report: false)
    }

    private static var timestamp: Int64 { Int64(Date().timeIntervalSince1970) }
    private func selectEndpoint(_ selected: AgentEndpoint, token: UUID) -> Bool {
        guard token == epoch, state == .connecting || state == .reconnecting else { return false }
        endpoint = selected
        armDeadline(token: token)
        return true
    }
    private func connectFrame(token: UUID) throws -> [String: JSONValue] {
        guard token == epoch, state == .connecting || state == .reconnecting, let endpoint else { throw CancellationError() }
        return try AgentAuthentication.connect(signer: signer, address: address, route: endpoint.route,
                                               sessionID: sessionID, timestamp: Self.timestamp,
                                               nonce: UUID().uuidString.lowercased())
    }
    private func route(_ frame: inout [String: JSONValue]) {
        if endpoint?.route == .relay { frame["to"] = .string(address) }
        else { frame.removeValue(forKey: "to") }
    }
    private func setState(_ value: State) {
        state = value
        emitter.yield(.stateChanged(value))
    }
    private func armDeadline(token: UUID) {
        deadline?.cancel()
        let id = UUID()
        deadlineID = id
        let timeout = connectTimeout
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            await self?.expireDeadline(id: id, token: token)
        }
    }
    private func expireDeadline(id: UUID, token: UUID) async {
        guard deadlineID == id, connectWaiter != nil else { return }
        await terminate(AgentSessionError.timeout, token: token, allowReconnect: true)
    }
    private func startMonitor(token: UUID) {
        guard token == epoch else { return }
        lastActivity = .now
        let interval = min(silenceTimeout, .seconds(5))
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                await self?.checkSilence(token: token)
            }
        }
    }
    private func checkSilence(token: UUID) async {
        guard token == epoch, lastActivity.duration(to: .now) >= silenceTimeout else { return }
        await terminate(AgentSessionError.timeout, token: token, allowReconnect: true)
    }
    private func cancelInput(id: String, token: UUID) async {
        guard inputID == id else { return }
        await terminate(CancellationError(), token: token)
    }
    private func handle(_ frame: AgentFrame, token: UUID) async {
        guard token == epoch else { return }
        lastActivity = .now
        if frame.type == "PING" {
            do { try await socket?.send(["type": "PONG"]) }
            catch { await terminate(error, token: token, allowReconnect: true) }
            return
        }
        if let id = frame.fields["requestId"]?.stringValue, let pending = providerRequests[id] {
            guard frame.type == pending.ackType,
                  frame.fields["invocationId"] == .string(pending.invocationID) else { return }
            if frame.fields["accepted"] == .bool(false) {
                finishProviderRequest(id, .failure(AgentSessionError.server(
                    message: "Work Room command rejected", code: frame.fields["reason"]?.stringValue)))
            } else if frame.fields["accepted"] == .bool(true),
                      frame.fields["stateRevision"] == .number(Double(pending.revision)) {
                finishProviderRequest(id, .success(WorkRoomCommandReceipt(
                    invocationID: pending.invocationID, stateRevision: pending.revision)))
            } else {
                finishProviderRequest(id, .failure(AgentSessionError.invalidFrame))
            }
            return
        }
        if let id = frame.fields["request_id"]?.stringValue, requestWaiters[id] != nil {
            if frame.type == "ERROR" {
                let error = AgentSessionError.server(
                    message: frame.fields["message"]?.stringValue ?? "Agent error",
                    code: frame.fields["code"]?.stringValue)
                finishRequest(id, with: .failure(error))
            } else {
                finishRequest(id, with: .success(frame))
            }
            return
        }
        switch frame.type {
        case "CONNECTED":
            guard AgentAuthentication.supports(frame.fields["protocol"]) else {
                await terminate(AgentSessionError.unsupportedProtocol, token: token); return
            }
            guard let id = frame.fields["session_id"]?.stringValue, !id.isEmpty else {
                await terminate(AgentSessionError.invalidFrame, token: token); return
            }
            if let previous = sessionID, previous != id { workRooms = WorkRoomIndex() }
            sessionID = id
            let extensions = frame.fields["protocol"]?.objectValue?["extensions"]?.objectValue
            supportsSessionSync = extensions?["session-sync"] == .string("0.1")
            authenticatedOnce = true
            deadline?.cancel(); deadline = nil; deadlineID = nil
            if connectWaiter != nil {
                setState(frame.fields["status"] == .string("running") ? .working : .connected)
                let waiter = connectWaiter; connectWaiter = nil
                waiter?.resume(returning: frame)
            }
        case "ONBOARD_REQUIRED":
            guard connectWaiter != nil else { break }
            deadline?.cancel(); deadline = nil; deadlineID = nil
            setState(.awaitingOnboarding)
        case "ONBOARD_SUCCESS":
            if connectWaiter != nil { setState(.connecting); armDeadline(token: token) }
        case "OUTPUT":
            guard state == .working else { break }
            if let inputID, let receivedID = frame.fields["input_id"]?.stringValue, receivedID != inputID { return }
            let waiter = inputWaiter
            inputWaiter = nil; inputID = nil
            setState(.connected)
            waiter?.resume(returning: AgentResult(text: frame.fields["result"]?.stringValue ?? "", frame: frame))
        case "ERROR":
            // A late reply to a history request must not fail the current prompt.
            if frame.fields["request_id"] != nil, connectWaiter == nil { break }
            let error = AgentSessionError.server(message: frame.fields["message"]?.stringValue ?? "Agent error",
                                                 code: frame.fields["code"]?.stringValue)
            if state == .awaitingOnboarding {
                // A bad invite code can be retried on the same pending CONNECT.
                emitter.yield(.failure(String(describing: error)))
            } else if connectWaiter != nil {
                emitter.yield(.frame(frame))
                await terminate(error, token: token); return
            } else {
                let waiter = inputWaiter; inputWaiter = nil; inputID = nil
                setState(.connected)
                waiter?.resume(throwing: error)
                emitter.yield(.failure(String(describing: error)))
            }
        default: break
        }
        workRooms.apply(frame)
        // Bound duplicate-answer tracking to approvals still present in the projection.
        answeredProviderApprovals.formIntersection(Set(workRooms.invocations.compactMap { $0.approvalToReview?.id }))
        emitter.yield(.frame(frame))
    }

    private func terminate(_ error: any Error, token: UUID, report: Bool = true, allowReconnect: Bool = false) async {
        guard token == epoch else { return }
        epoch = UUID()
        let transport = socket; socket = nil
        reader?.cancel(); reader = nil
        deadline?.cancel(); deadline = nil; deadlineID = nil
        monitor?.cancel(); monitor = nil
        let connect = connectWaiter; connectWaiter = nil
        let input = inputWaiter; inputWaiter = nil; inputID = nil
        let requests = requestWaiters; requestWaiters = [:]
        for id in Array(providerRequests.keys) { finishProviderRequest(id, .failure(error)) }
        answeredProviderApprovals.removeAll()
        supportsSessionSync = false
        workRooms.markDisconnected()
        let retry = allowReconnect && connectionWanted && authenticatedOnce && sessionID != nil
            && reconnectPolicy.maximumAttempts > 0 && Self.isRetryable(error)
        if !retry { connectionWanted = false; stopRecovery() }
        setState(retry ? .reconnecting : .disconnected)
        connect?.resume(throwing: error)
        input?.resume(throwing: error)
        for waiter in requests.values { waiter.resume(throwing: error) }
        if report { emitter.yield(.failure(String(describing: error))) }
        if retry, recoveryTask == nil { scheduleRecovery() }
        await transport?.disconnect()
    }

    private static func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError || error is DecodingError { return false }
        if let error = error as? AgentSessionError {
            return error == .timeout || error == .disconnected
        }
        if let error = error as? CommunicationError {
            return error == .notConnected
        }
        if let error = error as? URLError {
            // Certificate, URL and permission failures need configuration changes.
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                    .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable].contains(error.code)
        }
        let native = error as NSError
        if native.domain == NSPOSIXErrorDomain {
            return [ECONNRESET, ECONNABORTED, ENOTCONN, EPIPE, ETIMEDOUT, ENETDOWN,
                    ENETUNREACH, EHOSTUNREACH].contains(Int32(native.code))
        }
        return false
    }

    private func stopRecovery() {
        recoveryTask?.cancel(); recoveryTask = nil; recoveryID = nil
        reconnectAttempt = 0
    }

    private func scheduleRecovery() {
        guard let savedID = sessionID else { return }
        let id = UUID()
        recoveryID = id
        let policy = reconnectPolicy
        recoveryTask = Task { [weak self] in
            for attempt in 1...policy.maximumAttempts {
                guard await self?.prepareRecovery(id: id, attempt: attempt) == true else { return }
                do { try await Task.sleep(for: policy.delay(for: attempt)) } catch { return }
                guard !Task.isCancelled, await self?.recoveryID == id else { return }
                do {
                    _ = try await self?.openConnection(sessionID: savedID, recovering: true)
                    if await self?.completeRecovery(id: id) == true { return }
                } catch {
                    guard !Task.isCancelled, await self?.recoveryID == id else { return }
                }
            }
            await self?.exhaustRecovery(id: id)
        }
    }

    private func prepareRecovery(id: UUID, attempt: Int) -> Bool {
        guard recoveryID == id, connectionWanted else { return false }
        reconnectAttempt = attempt
        return true
    }

    private func completeRecovery(id: UUID) -> Bool {
        guard recoveryID == id, state == .connected || state == .working else { return false }
        recoveryTask = nil; recoveryID = nil; reconnectAttempt = 0
        return true
    }

    private func exhaustRecovery(id: UUID) {
        guard recoveryID == id else { return }
        recoveryTask = nil; recoveryID = nil; reconnectAttempt = 0
        connectionWanted = false
        setState(.disconnected)
        emitter.yield(.failure("Automatic reconnect attempts exhausted"))
    }

    deinit {
        reader?.cancel(); deadline?.cancel(); monitor?.cancel(); recoveryTask?.cancel()
        connectWaiter?.resume(throwing: AgentSessionError.disconnected)
        inputWaiter?.resume(throwing: AgentSessionError.disconnected)
        for waiter in requestWaiters.values { waiter.resume(throwing: AgentSessionError.disconnected) }
        for pending in providerRequests.values {
            pending.timer.cancel()
            pending.continuation.resume(throwing: AgentSessionError.disconnected)
        }
        emitter.finish()
    }
}
