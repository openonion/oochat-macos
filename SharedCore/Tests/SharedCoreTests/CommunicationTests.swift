import Foundation
import Testing
@testable import SharedCore

@Test func endpointRoutes() throws {
    let direct = try AgentEndpoint(baseURL: #require(URL(string: "https://agent.example/base/")), route: .direct)
    #expect(direct.webSocketURL.absoluteString == "wss://agent.example/base/ws")
    #expect(direct.infoURL.absoluteString == "https://agent.example/base/info")
    let relay = try AgentEndpoint(baseURL: #require(URL(string: "wss://relay.example")), route: .relay)
    #expect(relay.webSocketURL.absoluteString == "wss://relay.example/ws/input")
    #expect(relay.lookupURL.absoluteString == "wss://relay.example/ws/lookup")
    #expect(relay.httpURL.absoluteString == "https://relay.example")
    #expect(throws: CommunicationError.invalidEndpoint) {
        try AgentEndpoint(baseURL: #require(URL(string: "file:///tmp/agent")), route: .direct)
    }
}

@Test func jsonRoundTrip() throws {
    let data = Data(#"{"type":"chunk","text":"你好","nested":[null,true,2.5,{"done":false}]}"#.utf8)
    let value = try JSONDecoder().decode(JSONValue.self, from: data)
    #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value)) == value)
}

private final class StubSocket: WebSocketConnection, @unchecked Sendable {
    private struct State {
        var resumed = false
        var closed = false
        var sent: [URLSessionWebSocketTask.Message] = []
        var messages: [URLSessionWebSocketTask.Message]
    }
    private let lock = NSLock()
    private var state: State
    init(messages: [URLSessionWebSocketTask.Message]) { state = State(messages: messages) }
    private func access<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }
    var resumed: Bool { access { $0.resumed } }
    var closed: Bool { access { $0.closed } }
    var sent: [URLSessionWebSocketTask.Message] { access { $0.sent } }
    func resume() { access { $0.resumed = true } }
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        access { $0.closed = true }
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { access { $0.sent.append(message) } }
    func receive() async throws -> URLSessionWebSocketTask.Message { access { $0.messages.removeFirst() } }
}

@Test func socketFramesAndClose() async throws {
    let socket = StubSocket(messages: [.string(#"{"type":"chunk"}"#), .data(Data(#"{"type":"done"}"#.utf8))])
    let client = WebSocketClient(factory: { _ in socket })
    try await client.connect(to: #require(URL(string: "wss://agent.example/ws")))
    #expect(socket.resumed)
    try await client.send(["type": "GET_AGENT"])
    let sent = try #require(socket.sent.first)
    guard case .string(let text) = sent else { Issue.record("Expected a JSON text frame"); return }
    #expect(try JSONDecoder().decode([String: String].self, from: Data(text.utf8)) == ["type": "GET_AGENT"])
    let first: [String: String] = try await client.receive()
    let second: [String: String] = try await client.receive()
    #expect(first["type"] == "chunk")
    #expect(second["type"] == "done")
    await client.disconnect()
    #expect(socket.closed)
    await #expect(throws: CommunicationError.notConnected) { try await client.send(["type": "input"]) }
}

@Test func reconnectClosesPreviousSocket() async throws {
    let socket = StubSocket(messages: [])
    let client = WebSocketClient(factory: { _ in socket })
    let url = try #require(URL(string: "ws://localhost:8000/ws"))
    try await client.connect(to: url)
    try await client.connect(to: url)
    #expect(socket.closed)
    await #expect(throws: CommunicationError.invalidEndpoint) {
        try await client.connect(to: #require(URL(string: "https://agent.example")))
    }
}

private final class HTTPStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = request.url!.path == "/error" ? 403 : 200
        let data = Data((status == 403 ? "denied" : #"{"online":true}"#).utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func httpDecodingAndStatusError() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HTTPStub.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let client = HTTPClient(session: session)
    let result: [String: Bool] = try await client.get(#require(URL(string: "https://agent.example/info")))
    #expect(result["online"] == true)
    let posted: [String: Bool] = try await client.post(#require(URL(string: "https://agent.example/input")), body: ["prompt": "hello"])
    #expect(posted["online"] == true)
    await #expect(throws: CommunicationError.httpStatus(403, body: Data("denied".utf8))) {
        let _: [String: Bool] = try await client.get(#require(URL(string: "https://agent.example/error")))
    }
}
