import CryptoKit
import Foundation
import Testing
@testable import SharedCore

private let agentAddress = "0x" + String(repeating: "a", count: 64)

private final class AgentSocket: WebSocketConnection, @unchecked Sendable {
    let stream: AsyncThrowingStream<URLSessionWebSocketTask.Message, any Error>
    let incoming: AsyncThrowingStream<URLSessionWebSocketTask.Message, any Error>.Continuation
    private let lock = NSLock()
    private var messages: [[String: JSONValue]] = []
    let respond: @Sendable ([String: JSONValue]) -> [[String: JSONValue]]
    init(respond: @escaping @Sendable ([String: JSONValue]) -> [[String: JSONValue]] = { _ in [] }) {
        let pair = AsyncThrowingStream<URLSessionWebSocketTask.Message, any Error>.makeStream()
        stream = pair.stream; incoming = pair.continuation; self.respond = respond
    }
    var sent: [[String: JSONValue]] { lock.withLock { messages } }
    func resume() {}
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        incoming.finish(throwing: AgentSessionError.disconnected)
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard case .string(let text) = message else { throw AgentSessionError.invalidFrame }
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
        lock.withLock { messages.append(fields) }
        for response in respond(fields) { try push(response) }
    }
    func push(_ fields: [String: JSONValue]) throws {
        incoming.yield(.data(try JSONEncoder().encode(fields)))
    }
    func receive() async throws -> URLSessionWebSocketTask.Message {
        var iterator = stream.makeAsyncIterator()
        guard let message = try await iterator.next() else { throw AgentSessionError.disconnected }
        return message
    }
}

private func makeSession(_ socket: AgentSocket, route: AgentEndpoint.Route = .direct,
                         timeout: Duration = .seconds(2), silence: Duration = .seconds(60)) throws -> AgentSession {
    try AgentSession(address: agentAddress,
                     endpoint: AgentEndpoint(baseURL: #require(URL(string: "https://agent.example")), route: route),
                     signer: AgentIdentity(), connectTimeout: timeout, silenceTimeout: silence, reconnectPolicy: .disabled,
                     socketFactory: { _ in socket })
}
private let connected: [String: JSONValue] = ["type": .string("CONNECTED"), "session_id": .string("session-1"),
                                            "protocol": AgentAuthentication.descriptor]

@Test func identityMatchesRFC8032Vector() throws {
    // RFC 8032 Ed25519 test 1: empty message, fixed seed and public key.
    let seed = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
    let bytes = stride(from: 0, to: seed.count, by: 2).map { index in
        UInt8(seed.dropFirst(index).prefix(2), radix: 16)!
    }
    let identity = try AgentIdentity(privateKey: Data(bytes))
    #expect(identity.address == "0xd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
    let signature = try identity.sign(Data())
    let publicKey = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(bytes)).publicKey
    func unhex(_ value: String) -> Data {
        Data(stride(from: 0, to: value.count, by: 2).map { UInt8(value.dropFirst($0).prefix(2), radix: 16)! })
    }
    let reference = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
    // Valid Ed25519 signatures need not be byte-identical: current CryptoKit
    // may randomize the signing nonce. Both must verify under the same key.
    #expect(publicKey.isValidSignature(unhex(reference), for: Data()))
    #expect(publicKey.isValidSignature(unhex(signature), for: Data()))
}

private struct CaptureSigner: AgentSigner {
    let address = "0x" + String(repeating: "b", count: 64)
    func sign(_ message: Data) throws -> String { String(decoding: message, as: UTF8.self) }
}

@Test func connectMatchesReactAuthenticationBytes() throws {
    let frame = try AgentAuthentication.connect(signer: CaptureSigner(), address: agentAddress, route: .relay,
                                               sessionID: "old-session", timestamp: 1_800_000_000, nonce: "fixed-nonce")
    // Equivalent to auth.ts sortedStringify when requesting Session Sync.
    let expected = "{\"extensions\":{\"session-sync\":[\"0.1\"]},\"nonce\":\"fixed-nonce\",\"timestamp\":1800000000,\"to\":\"\(agentAddress)\"}"
    #expect(frame["signature"] == .string(expected))
    #expect(frame["to"] == .string(agentAddress))
    #expect(frame["session_id"] == .string("old-session"))
    #expect(frame["type"] == .string("CONNECT"))
    let direct = try AgentAuthentication.connect(signer: CaptureSigner(), address: agentAddress, route: .direct,
                                                sessionID: nil, timestamp: 0, nonce: "x")
    #expect(direct["to"] == nil)
    #expect(direct["payload"]?.objectValue?["to"] == .string(agentAddress))
}

@Test func persistentPromptFlowAndRelayRouting() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [["type": .string("PING")], connected]
        case .string("INPUT"):
            return [["type": .string("chunk"), "text": .string("你好")],
                    ["type": .string("OUTPUT"), "result": .string("你好"), "input_id": frame["input_id"]!]]
        default: return []
        }
    }
    let session = try makeSession(socket, route: .relay)
    _ = try await session.connect()
    let result = try await session.sendPrompt("hello", images: ["data:image/png;base64,AA=="],
                                              files: [AgentFile(name: "a.txt", dataURL: "data:text/plain;base64,YQ==")])
    #expect(result.text == "你好")
    #expect(await session.state == .connected)
    _ = try await session.sendPrompt("again")
    let sent = socket.sent
    #expect(sent.filter { $0["type"] == .string("CONNECT") }.count == 1)
    #expect(sent.contains { $0["type"] == .string("PONG") })
    let inputs = sent.filter { $0["type"] == .string("INPUT") }
    #expect(inputs.count == 2)
    #expect(inputs[0]["to"] == .string(agentAddress))
    #expect(inputs[0]["signature"] == nil)
    #expect(inputs[0]["files"] == .array([.object(["name": .string("a.txt"), "data": .string("data:text/plain;base64,YQ==")])]))
    var sawChunk = false
    for await event in session.events {
        if case .frame(let frame) = event, frame.type == "chunk" { sawChunk = true; break }
    }
    #expect(sawChunk)
    await session.disconnect()
}

@Test func rejectsIncompatibleProtocol() async throws {
    let socket = AgentSocket { _ in [["type": .string("CONNECTED"), "session_id": .string("s"),
                                     "protocol": .object(["name": .string("oip"), "version": .string("99")])]] }
    let session = try makeSession(socket)
    await #expect(throws: AgentSessionError.unsupportedProtocol) { try await session.connect() }
    #expect(await session.state == .disconnected)
}

@Test func handshakeTimeout() async throws {
    let session = try makeSession(AgentSocket(), timeout: .milliseconds(20))
    await #expect(throws: AgentSessionError.timeout) { try await session.connect() }
    #expect(await session.state == .disconnected)
}

@Test func onboardingWaitsAndRetriesWithoutResendingConnect() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [["type": .string("ONBOARD_REQUIRED")]]
        case .string("ONBOARD_SUBMIT"):
            if frame["payload"]?.objectValue?["invite_code"] == .string("bad") {
                return [["type": .string("ERROR"), "message": .string("Invalid invite code")]]
            }
            return [["type": .string("ONBOARD_SUCCESS")], connected]
        default: return []
        }
    }
    let session = try makeSession(socket)
    let task = Task { try await session.connect() }
    for await event in session.events {
        if case .frame(let frame) = event {
            if frame.type == "ONBOARD_REQUIRED" { try await session.submitInviteCode("bad") }
            if frame.type == "ERROR" { try await session.submitInviteCode("good") }
            if frame.type == "CONNECTED" { break }
        }
    }
    _ = try await task.value
    #expect(socket.sent.filter { $0["type"] == .string("CONNECT") }.count == 1)
    #expect(socket.sent.filter { $0["type"] == .string("ONBOARD_SUBMIT") }.count == 2)
    await session.disconnect()
}

@Test func serverErrorKeepsAuthenticatedConnection() async throws {
    let socket = AgentSocket { frame in
        if frame["type"] == .string("CONNECT") { return [connected] }
        if frame["type"] == .string("INPUT") {
            return [["type": .string("ERROR"), "message": .string("Rejected"), "code": .string("DENIED")]]
        }
        return []
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.server(message: "Rejected", code: "DENIED")) {
        try await session.sendPrompt("hello")
    }
    #expect(await session.state == .connected)
    #expect(socket.sent.last?["to"] == nil)
    await session.disconnect()
}

@Test func inputCancellationSettlesAndCloses() async throws {
    let socket = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let task = Task { try await session.sendPrompt("hello") }
    for await event in session.events {
        if case .stateChanged(.working) = event { break }
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await session.state == .disconnected)
}

@Test func silenceFailsPendingPrompt() async throws {
    let socket = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let session = try makeSession(socket, silence: .milliseconds(30))
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.timeout) { try await session.sendPrompt("hello") }
}

@Test func cancellationDuringHandshake() async throws {
    let session = try makeSession(AgentSocket())
    let attempt = Task { try await session.connect() }
    for await event in session.events {
        if case .stateChanged(.connecting) = event { break }
    }
    attempt.cancel()
    await #expect(throws: CancellationError.self) { try await attempt.value }
    #expect(await session.state == .disconnected)
}

@Test func socketFailureSettlesPromptAndConcurrentPromptIsRejected() async throws {
    let socket = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let attempt = Task { try await session.sendPrompt("first") }
    for await event in session.events {
        if case .stateChanged(.working) = event { break }
    }
    await #expect(throws: AgentSessionError.busy) { try await session.sendPrompt("second") }
    socket.incoming.finish(throwing: AgentSessionError.disconnected)
    await #expect(throws: AgentSessionError.disconnected) { try await attempt.value }
    #expect(await session.state == .disconnected)
}

private final class SocketQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [AgentSocket]
    init(_ sockets: [AgentSocket]) { self.sockets = sockets }
    func next() -> AgentSocket { lock.withLock { sockets.removeFirst() } }
    var remaining: Int { lock.withLock { sockets.count } }
}

@Test func reconnectResumesSessionWithoutReplayingInput() async throws {
    let first = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let second = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let queue = SocketQueue([first, second])
    let session = try AgentSession(address: agentAddress,
                                  endpoint: AgentEndpoint(baseURL: #require(URL(string: "https://agent.example")), route: .direct),
                                  signer: AgentIdentity(), socketFactory: { _ in queue.next() })
    _ = try await session.connect()
    let id = await session.sessionID
    await session.disconnect()
    _ = try await session.connect(sessionID: id)
    #expect(second.sent.first?["session_id"] == .string("session-1"))
    #expect(second.sent.count == 1)
    await session.disconnect()
}

@Test func sessionAutomaticallyDiscoversBeforeSignedHandshake() async throws {
    let http = discoveryTestSession("integration")
    defer { http.invalidateAndCancel() }
    let socket = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let discovery = try AgentEndpointDiscovery(relayURL: #require(URL(string: "wss://relay.example")), session: http)
    let session = try AgentSession(address: agentAddress, signer: AgentIdentity(), discovery: discovery,
                                  socketFactory: { url in
        #expect(url.absoluteString == "wss://direct.example/ws")
        return socket
    })
    _ = try await session.connect()
    #expect(await session.endpoint?.route == .direct)
    #expect(socket.sent.first?["to"] == nil)
    #expect(socket.sent.first?["payload"]?.objectValue?["to"] == .string(agentAddress))
    await session.disconnect()
}

private func waitForEvent(_ session: AgentSession,
                          matching predicate: @escaping @Sendable (AgentSession.Event) -> Bool) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            for await event in session.events { if predicate(event) { return } }
            throw CancellationError()
        }
        group.addTask { try await Task.sleep(for: .seconds(2)); throw AgentSessionError.timeout }
        defer { group.cancelAll() }
        try await group.next()
    }
}

private func reconnectSession(_ queue: SocketQueue, attempts: Int = 3,
                              delay: Duration = .milliseconds(1)) throws -> AgentSession {
    try AgentSession(address: agentAddress,
                     endpoint: AgentEndpoint(baseURL: #require(URL(string: "https://agent.example")), route: .direct),
                     signer: AgentIdentity(), connectTimeout: .milliseconds(30),
                     reconnectPolicy: AgentReconnectPolicy(maximumAttempts: attempts, initialDelay: delay, maximumDelay: .milliseconds(20)),
                     socketFactory: { _ in queue.next() })
}

@Test func automaticReconnectResumesWithoutReplayingInterruptedPrompt() async throws {
    let first = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    var running = connected
    running["status"] = .string("running")
    let resumed = running
    let second = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [resumed] : [] }
    let queue = SocketQueue([first, second])
    let session = try reconnectSession(queue)
    _ = try await session.connect()
    let input = Task { try await session.sendPrompt("only once") }
    try await waitForEvent(session) { if case .stateChanged(.working) = $0 { true } else { false } }
    first.incoming.finish(throwing: URLError(.networkConnectionLost))
    await #expect(throws: URLError.self) { try await input.value }
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "CONNECTED" } else { false } }
    #expect(await session.state == .working)
    #expect(second.sent.count == 1)
    #expect(second.sent.first?["session_id"] == .string("session-1"))
    #expect(second.sent.first?["signature"] != first.sent.first?["signature"])
    await #expect(throws: AgentSessionError.busy) { try await session.sendPrompt("too soon") }
    try second.push(["type": .string("OUTPUT"), "input_id": .string("original-input"), "result": .string("resumed output")])
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "OUTPUT" } else { false } }
    #expect(await session.state == .connected)
    #expect(second.sent.allSatisfy { $0["type"] != .string("INPUT") })
    await session.disconnect()
}

@Test func reconnectRetriesHandshakeTimeoutThenSucceeds() async throws {
    let first = AgentSocket { _ in [connected] }
    let unavailable = AgentSocket()
    let recovered = AgentSocket { _ in [connected] }
    let queue = SocketQueue([first, unavailable, recovered])
    let session = try reconnectSession(queue)
    _ = try await session.connect()
    // Consume the first CONNECTED so the next one belongs to recovery.
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "CONNECTED" } else { false } }
    first.incoming.finish(throwing: URLError(.networkConnectionLost))
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "CONNECTED" } else { false } }
    #expect(queue.remaining == 0)
    #expect(await session.state == .connected)
    #expect(recovered.sent.first?["session_id"] == .string("session-1"))
    await session.disconnect()
}

@Test func retryBudgetExhaustionStopsRecovery() async throws {
    let first = AgentSocket { _ in [connected] }
    let queue = SocketQueue([first, AgentSocket(), AgentSocket()])
    let session = try reconnectSession(queue, attempts: 2)
    _ = try await session.connect()
    first.incoming.finish(throwing: URLError(.notConnectedToInternet))
    try await waitForEvent(session) {
        if case .failure(let message) = $0 { message == "Automatic reconnect attempts exhausted" } else { false }
    }
    #expect(queue.remaining == 0)
    #expect(await session.state == .disconnected)
    await session.disconnect()
}

@Test func explicitDisconnectCancelsScheduledRetry() async throws {
    let first = AgentSocket { _ in [connected] }
    let queue = SocketQueue([first, AgentSocket()])
    let session = try reconnectSession(queue, delay: .milliseconds(30))
    _ = try await session.connect()
    first.incoming.finish(throwing: URLError(.networkConnectionLost))
    try await waitForEvent(session) { if case .stateChanged(.reconnecting) = $0 { true } else { false } }
    await session.disconnect()
    try await Task.sleep(for: .milliseconds(60))
    #expect(queue.remaining == 1)
    #expect(await session.state == .disconnected)
}

@Test func incompatibleRecoveryProtocolStopsFurtherAttempts() async throws {
    let first = AgentSocket { _ in [connected] }
    let bad = AgentSocket { _ in [["type": .string("CONNECTED"), "session_id": .string("session-1"),
                                  "protocol": .object(["name": .string("oip"), "version": .string("99")])]] }
    let queue = SocketQueue([first, bad, AgentSocket()])
    let session = try reconnectSession(queue)
    _ = try await session.connect()
    first.incoming.finish(throwing: URLError(.networkConnectionLost))
    try await waitForEvent(session) { if case .stateChanged(.disconnected) = $0 { true } else { false } }
    #expect(queue.remaining == 1)
    #expect(await session.state == .disconnected)
    await session.disconnect()
}

@Test func initialConnectFailureDoesNotStartBackgroundRetries() async throws {
    let queue = SocketQueue([AgentSocket(), AgentSocket()])
    let session = try reconnectSession(queue)
    await #expect(throws: AgentSessionError.timeout) { try await session.connect() }
    #expect(queue.remaining == 1)
    #expect(await session.state == .disconnected)
}

@Test func reconnectPolicyBackoffCapsAndCanBeDisabled() {
    let policy = AgentReconnectPolicy(maximumAttempts: 5, initialDelay: .seconds(1), maximumDelay: .seconds(3))
    #expect((1...5).map { policy.delay(for: $0) } == [.seconds(1), .seconds(2), .seconds(3), .seconds(3), .seconds(3)])
    #expect(AgentReconnectPolicy.disabled.maximumAttempts == 0)
}

@Test func automaticReconnectResolvesEndpointAgain() async throws {
    let http = discoveryTestSession("integration-reconnect")
    defer { http.invalidateAndCancel() }
    let first = AgentSocket { _ in [connected] }
    let second = AgentSocket { _ in [connected] }
    let queue = SocketQueue([first, second])
    let discovery = try AgentEndpointDiscovery(relayURL: #require(URL(string: "wss://relay.example")), session: http)
    let session = try AgentSession(address: agentAddress, signer: AgentIdentity(), discovery: discovery,
        reconnectPolicy: AgentReconnectPolicy(maximumAttempts: 1, initialDelay: .milliseconds(1), maximumDelay: .milliseconds(1)),
        socketFactory: { _ in queue.next() })
    _ = try await session.connect()
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "CONNECTED" } else { false } }
    first.incoming.finish(throwing: URLError(.networkConnectionLost))
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "CONNECTED" } else { false } }
    let requests = discoveryTestRequests("integration-reconnect")
    #expect(requests.filter { $0.url?.path.contains("/api/agents/") == true }.count == 2)
    #expect(requests.filter { $0.url?.path == "/info" }.count == 2)
    await session.disconnect()
}

@Test func cancellingPromptDisablesAutomaticRecovery() async throws {
    let first = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let queue = SocketQueue([first, AgentSocket()])
    let session = try reconnectSession(queue, delay: .milliseconds(10))
    _ = try await session.connect()
    let attempt = Task { try await session.sendPrompt("cancel me") }
    try await waitForEvent(session) { if case .stateChanged(.working) = $0 { true } else { false } }
    attempt.cancel()
    await #expect(throws: CancellationError.self) { try await attempt.value }
    try await Task.sleep(for: .milliseconds(20))
    #expect(queue.remaining == 1)
    #expect(await session.state == .disconnected)
}

private let connectedWithSync: [String: JSONValue] = [
    "type": .string("CONNECTED"), "session_id": .string("session-1"),
    "protocol": .object(["name": .string("oip"), "version": .string("0.1"),
                         "extensions": .object(["session-sync": .string("0.1")])]),
]

private func summary(_ id: String, _ title: String) -> JSONValue {
    .object(["session_id": .string(id), "title": .string(title), "activity": .string("idle"),
             "updated_at": .string("2026-10-21T10:00:00.123456Z")])
}

@Test func connectRequestsSessionSync() throws {
    let frame = try AgentAuthentication.connect(signer: CaptureSigner(), address: agentAddress,
                                               route: .direct, sessionID: nil, timestamp: 0, nonce: "x")
    let extensions = frame["payload"]?.objectValue?["extensions"]?.objectValue
    #expect(extensions?["session-sync"] == .array([.string("0.1")]))
}

@Test func syncSessionsSendsSignedCommandAndParsesResult() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_SYNC"):
            return [["type": .string("SESSION_SYNC_RESULT"), "request_id": frame["request_id"]!,
                     "sessions": .array([summary("s1", "Translate the report")]),
                     "removed_session_ids": .array([]), "cursor": .string("cursor-1")]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    #expect(await session.supportsSessionSync)
    let page = try await session.syncSessions()
    #expect(page.isSnapshot)
    #expect(page.cursor == "cursor-1")
    #expect(page.sessions.map(\.title) == ["Translate the report"])
    #expect(page.sessions.first?.updatedAt != nil)
    let request = try #require(socket.sent.first { $0["type"] == .string("SESSION_SYNC") })
    let payload = try #require(request["payload"]?.objectValue)
    #expect(payload["type"] == .string("SESSION_SYNC"))
    #expect(payload["to"] == .string(agentAddress))
    #expect(payload["nonce"]?.stringValue?.isEmpty == false)
    #expect(payload["cursor"] == nil)
    #expect(request["request_id"] == payload["request_id"])
    #expect(request["signature"]?.stringValue?.isEmpty == false)
    #expect(request["to"] == nil)
    #expect(await session.state == .connected)
    await session.disconnect()
}

@Test func syncSessionsFollowsPagesUntilCursor() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_SYNC"):
            if frame["page_token"] == nil {
                return [["type": .string("SESSION_SYNC_RESULT"), "request_id": frame["request_id"]!,
                         "sessions": .array([summary("s1", "First")]),
                         "next_page_token": .string("page-2")]]
            }
            return [["type": .string("SESSION_SYNC_RESULT"), "request_id": frame["request_id"]!,
                     "sessions": .array([summary("s2", "Second")]), "cursor": .string("final")]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let page = try await session.syncSessions(cursor: "old")
    #expect(page.sessions.map(\.id) == ["s1", "s2"])
    #expect(page.cursor == "final")
    #expect(!page.isSnapshot)
    let requests = socket.sent.filter { $0["type"] == .string("SESSION_SYNC") }
    #expect(requests.count == 2)
    #expect(requests[0]["cursor"] == .string("old"))
    #expect(requests[1]["cursor"] == nil)
    #expect(requests[1]["page_token"] == .string("page-2"))
    await session.disconnect()
}

@Test func expiredCursorFallsBackToFullSync() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_SYNC"):
            if frame["cursor"] != nil {
                return [["type": .string("ERROR"), "request_id": frame["request_id"]!,
                         "code": .string("cursor_expired"), "message": .string("expired")]]
            }
            return [["type": .string("SESSION_SYNC_RESULT"), "request_id": frame["request_id"]!,
                     "sessions": .array([]), "cursor": .string("fresh")]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let page = try await session.syncSessions(cursor: "stale")
    #expect(page.isSnapshot)
    #expect(page.cursor == "fresh")
    await session.disconnect()
}

@Test func historyErrorDoesNotEndConnection() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_SYNC"):
            return [["type": .string("ERROR"), "request_id": frame["request_id"]!,
                     "code": .string("rate_limited"), "message": .string("slow down")]]
        case .string("INPUT"):
            return [["type": .string("OUTPUT"), "result": .string("ok"),
                     "input_id": frame["input_id"]!]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.server(message: "slow down", code: "rate_limited")) {
        try await session.syncSessions()
    }
    #expect(await session.state == .connected)
    #expect(try await session.sendPrompt("hi").text == "ok")
    await session.disconnect()
}

@Test func syncSessionsNeedsNegotiatedExtension() async throws {
    let socket = AgentSocket { _ in [connected] }
    let session = try makeSession(socket)
    _ = try await session.connect()
    #expect(await !session.supportsSessionSync)
    await #expect(throws: AgentSessionError.unsupportedProtocol) { try await session.syncSessions() }
    #expect(!socket.sent.contains { $0["type"] == .string("SESSION_SYNC") })
    await session.disconnect()
}

@Test func watchSessionsWaitsForAcknowledgement() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_WATCH"):
            return [["type": .string("SESSION_WATCHED"), "request_id": frame["request_id"]!,
                     "cursor": frame["cursor"]!]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    try await session.watchSessions(cursor: "cursor-1")
    let request = try #require(socket.sent.first { $0["type"] == .string("SESSION_WATCH") })
    #expect(request["payload"]?.objectValue?["cursor"] == .string("cursor-1"))
    await session.disconnect()
}

private func record(_ sequence: Int, _ type: String, _ content: String) -> JSONValue {
    .object(["sequence": .number(Double(sequence)), "record_id": .string("r\(sequence)"),
             "kind": .string(type == "user" ? "input" : "event"),
             "data": .object(["id": .string("m\(sequence)"), "type": .string(type),
                              "content": .string(content)])])
}

@Test func fetchTranscriptReadsMessagesAcrossPages() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_GET"):
            if frame["page_token"] == nil {
                return [["type": .string("SESSION_SNAPSHOT"), "request_id": frame["request_id"]!,
                         "records": .array([record(1, "user", "hello"),
                                            record(2, "tool_call", "bash")]),
                         "next_page_token": .string("p2")]]
            }
            return [["type": .string("SESSION_SNAPSHOT"), "request_id": frame["request_id"]!,
                     "records": .array([record(3, "agent", "hi there")])]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let transcript = try await session.fetchTranscript(sessionID: "old-1")
    #expect(transcript == [TranscriptMessage(isUser: true, text: "hello"),
                           TranscriptMessage(isUser: false, text: "hi there")])
    let requests = socket.sent.filter { $0["type"] == .string("SESSION_GET") }
    #expect(requests.count == 2)
    #expect(requests[0]["payload"]?.objectValue?["session_id"] == .string("old-1"))
    #expect(requests[0]["signature"]?.stringValue?.isEmpty == false)
    #expect(requests[1]["page_token"] == .string("p2"))
    await session.disconnect()
}

@Test func fetchTranscriptReportsMissingSession() async throws {
    let socket = AgentSocket { frame in
        switch frame["type"] {
        case .string("CONNECT"): return [connectedWithSync]
        case .string("SESSION_GET"):
            return [["type": .string("ERROR"), "request_id": frame["request_id"]!,
                     "code": .string("not_found"), "message": .string("session not found")]]
        default: return []
        }
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.server(message: "session not found", code: "not_found")) {
        try await session.fetchTranscript(sessionID: "gone")
    }
    #expect(await session.state == .connected)
    await session.disconnect()
}

@Test(.timeLimit(.minutes(1))) func toolActivityIsDeliveredBeforeFinalOutput() async throws {
    let socket = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let session = try makeSession(socket)
    _ = try await session.connect()
    let resultTask = Task { try await session.sendPrompt("stream a reply") }
    while await session.state != .working { await Task.yield() }
    try socket.push(["type": .string("tool_call"), "tool_id": .string("t1"), "name": .string("search")])
    var progress = AgentRunProgress(); progress.begin()
    for await event in session.events {
        if case .frame(let frame) = event { progress.consume(frame) }
        if !progress.actions.isEmpty { break }
    }
    // No OUTPUT has been sent: the tool action is already visible.
    #expect(await session.state == .working)
    #expect(progress.actions.first?.title == "search")
    #expect(progress.actions.first?.status == .running)
    try socket.push(["type": .string("OUTPUT"), "result": .string("Final reply")])
    #expect(try await resultTask.value.text == "Final reply")
    await session.disconnect()
}

@Test(.timeLimit(.minutes(1))) func sessionProjectsWorkRoomBeforeDeliveringRawProviderEvent() async throws {
    let invocation: [String: JSONValue] = ["type": .string("provider_invocation"), "provider": .string("codex"),
                                          "invocationId": .string("run-1"), "parentToolCallId": .string("tool-1"),
                                          "status": .string("running"), "stateRevision": .number(1)]
    let socket = AgentSocket { frame in
        if frame["type"] == .string("CONNECT") { return [connected] }
        if frame["type"] == .string("INPUT") { return [invocation, ["type": .string("OUTPUT"), "result": .string("Done")]] }
        return []
    }
    let session = try makeSession(socket)
    let observed = Task { () -> WorkRoomIndex in
        for await event in session.events {
            if case .frame(let frame) = event, frame.type == "provider_invocation" { return await session.workRooms }
        }
        return WorkRoomIndex()
    }
    _ = try await session.connect()
    _ = try await session.sendPrompt("Run a coding task")
    let index = await observed.value
    #expect(index.invocations.first?.id == "run-1")
    #expect(index.isConnected)
    #expect(await session.workRooms.invocations.first?.status == .running)
    await session.disconnect()
    #expect(await session.workRooms.isConnected == false)
    #expect(await session.workRooms.invocations.count == 1)
}

@Test func sessionRetainsRoomsOnSameConversationAndResetsThemOnSwitch() async throws {
    let snapshot: [String: JSONValue] = ["type": .string("provider_invocation"), "provider": .string("codex"),
                                        "id": .string("run-1"), "parentToolCallId": .string("tool-1"),
                                        "status": .string("completed"), "stateRevision": .number(1)]
    let first = AgentSocket { frame in
        if frame["type"] == .string("CONNECT") {
            return [connected.merging(["chat_items": .array([.object(snapshot)])]) { _, new in new }]
        }
        return []
    }
    let second = AgentSocket { frame in frame["type"] == .string("CONNECT") ? [connected] : [] }
    let third = AgentSocket { frame in
        frame["type"] == .string("CONNECT") ? [connected.merging(["session_id": .string("session-2")]) { _, new in new }] : []
    }
    let queue = SocketQueue([first, second, third])
    let session = try AgentSession(address: agentAddress,
                                  endpoint: AgentEndpoint(baseURL: #require(URL(string: "https://agent.example")), route: .direct),
                                  signer: AgentIdentity(), socketFactory: { _ in queue.next() })
    _ = try await session.connect()
    #expect(await session.workRooms.invocations.count == 1)
    await session.disconnect()
    _ = try await session.connect(sessionID: "session-1")
    #expect(await session.workRooms.invocations.count == 1)
    await session.disconnect()
    _ = try await session.connect(sessionID: "session-2")
    #expect(await session.workRooms.invocations.isEmpty)
    await session.disconnect()
}

private let controllableRoom: [String: JSONValue] = [
    "type": .string("provider_invocation"), "id": .string("run-control"),
    "provider": .string("codex"), "parentToolCallId": .string("tool-control"),
    "status": .string("running"), "stateRevision": .number(7),
]
private var connectedWithRoom: [String: JSONValue] {
    connected.merging(["chat_items": .array([.object(controllableRoom)])]) { _, new in new }
}

@Test func workRoomCommandsRequireExactACKAndNeverInventLifecycle() async throws {
    let socket = AgentSocket { frame in
        if frame["type"] == .string("CONNECT") { return [connectedWithRoom] }
        guard let type = frame["type"]?.stringValue, type.hasPrefix("PROVIDER_") else { return [] }
        let ack: [String: JSONValue] = ["type": .string(type + "_ACK"),
            "requestId": frame["requestId"]!, "invocationId": frame["invocationId"]!,
            "accepted": .bool(true), "stateRevision": .number(7)]
        // An unrelated task's ACK with our request ID must not resolve this call.
        return [ack.merging(["invocationId": .string("other-run")]) { _, new in new }, ack]
    }
    let session = try makeSession(socket, route: .relay)
    _ = try await session.connect()
    let receipt = try await session.sendWorkRoomMessage(invocationID: "run-control", text: "  Continue  ", stateRevision: 7)
    #expect(receipt.stateRevision == 7)
    _ = try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 7)
    #expect(await session.workRooms.invocations.first?.status == .running)
    #expect(await session.workRooms.invocations.first?.messages.isEmpty == true)
    let sent = try #require(socket.sent.first { $0["type"] == .string("PROVIDER_INPUT") })
    #expect(sent["text"] == .string("Continue"))
    #expect(sent["payload"]?.objectValue?["invocationId"] == .string("run-control"))
    #expect(sent["payload"]?.objectValue?["stateRevision"] == .number(7))
    #expect(sent["signature"]?.stringValue?.isEmpty == false)
    #expect(sent["to"] == .string(agentAddress))
    await #expect(throws: AgentSessionError.invalidFrame) {
        try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 6)
    }
    await session.disconnect()
}

@Test func workRoomRejectsACKWithWrongRevisionAndHostRefusal() async throws {
    let socket = AgentSocket { frame in
        if frame["type"] == .string("CONNECT") { return [connectedWithRoom] }
        guard let type = frame["type"]?.stringValue, type.hasPrefix("PROVIDER_") else { return [] }
        return [["type": .string(type + "_ACK"), "requestId": frame["requestId"]!,
                 "invocationId": frame["invocationId"]!, "accepted": .bool(type == "PROVIDER_INPUT"),
                 "stateRevision": .number(8), "reason": .string("not_active")]]
    }
    let session = try makeSession(socket)
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.invalidFrame) {
        try await session.sendWorkRoomMessage(invocationID: "run-control", text: "Hello", stateRevision: 7)
    }
    await #expect(throws: AgentSessionError.server(message: "Work Room command rejected", code: "not_active")) {
        try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 7)
    }
    await session.disconnect()
}

@Test func workRoomCommandTimeoutCancellationAndDisconnectReleaseWaiters() async throws {
    let socket = AgentSocket { $0["type"] == .string("CONNECT") ? [connectedWithRoom] : [] }
    let session = try makeSession(socket, timeout: .milliseconds(80))
    _ = try await session.connect()
    await #expect(throws: AgentSessionError.timeout) {
        try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 7)
    }
    let attempt = Task { try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 7) }
    try await Task.sleep(for: .milliseconds(10))
    attempt.cancel()
    await #expect(throws: CancellationError.self) { try await attempt.value }
    let pending = Task { try await session.stopWorkRoom(invocationID: "run-control", stateRevision: 7) }
    try await Task.sleep(for: .milliseconds(10))
    await session.disconnect()
    await #expect(throws: AgentSessionError.disconnected) { try await pending.value }
}

@Test func workRoomApprovalNamesExactRequestAndCannotApproveUnknownBoundary() async throws {
    var run = controllableRoom
    run["status"] = .string("awaiting_approval")
    let handshake = connected.merging(["chat_items": .array([.object(run)])]) { _, new in new }
    let socket = AgentSocket { $0["type"] == .string("CONNECT") ? [handshake] : [] }
    let session = try makeSession(socket)
    _ = try await session.connect()
    func approval(_ id: String, scope: String, description: String) -> [String: JSONValue] {
        ["type": .string("approval_needed"), "id": .string(id), "invocationId": .string("run-control"),
         "parentToolCallId": .string("tool-control"), "provider": .string("codex"),
         "providerApproval": .object(["action": .string("Run a workspace command"),
             "reason": .string("Codex requested approval to continue"),
             "scopeClassification": .string(scope), "scope": .string(description),
             "allowOnce": .bool(true), "allowSession": .bool(true)])]
    }
    try socket.push(approval("approval-unknown", scope: "unknown", description: "Boundary could not be verified"))
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.type == "approval_needed" } else { false } }
    await #expect(throws: AgentSessionError.invalidFrame) {
        try await session.respondToWorkRoomApproval(invocationID: "run-control", approvalID: "approval-unknown",
                                                  stateRevision: 7, decision: .allowOnce)
    }
    #expect(!socket.sent.contains { $0["type"] == .string("APPROVAL_RESPONSE") })
    try socket.push(approval("approval-safe", scope: "workroom", description: "This Work Room only"))
    try await waitForEvent(session) { if case .frame(let frame) = $0 { frame.fields["id"] == .string("approval-safe") } else { false } }
    try await session.respondToWorkRoomApproval(invocationID: "run-control", approvalID: "approval-safe",
                                              stateRevision: 7, decision: .allowOnce)
    let response = try #require(socket.sent.last { $0["type"] == .string("APPROVAL_RESPONSE") })
    #expect(response["request_id"] == .string("approval-safe"))
    #expect(response["payload"]?.objectValue?["approved"] == .bool(true))
    #expect(await session.workRooms.invocations.first?.status == .awaitingApproval)
    await #expect(throws: AgentSessionError.invalidFrame) {
        try await session.respondToWorkRoomApproval(invocationID: "run-control", approvalID: "approval-safe",
                                                  stateRevision: 7, decision: .allowSession)
    }
    await session.disconnect()
}
