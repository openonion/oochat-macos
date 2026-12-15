import Foundation
import Testing
@testable import SharedCore

private let discoveryAddress = "0x" + String(repeating: "a", count: 64)

private final class DiscoveryRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URLRequest] = []
    func append(_ value: URLRequest) { lock.withLock { values.append(value) } }
    func matching(_ scenario: String) -> [URLRequest] {
        lock.withLock { values.filter { $0.value(forHTTPHeaderField: "X-Case") == scenario } }
    }
}

private final class DiscoveryStub: URLProtocol, @unchecked Sendable {
    static let requests = DiscoveryRequests()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let scenario = request.value(forHTTPHeaderField: "X-Case") ?? ""
        if scenario == "cancel" || scenario == "deadline" { return }
        let url = request.url!
        let isLookup = url.path.contains("/api/agents/")
        var status = 200
        var body = "{}"
        if isLookup {
            switch scenario {
            case "success", "integration", "integration-reconnect":
                body = #"{"endpoints":["https://direct.example"]}"#
            case "candidates":
                body = #"{"endpoints":["https://public.example","http://172.20.1.2:8000","http://localhost:8000","http://localhost:8000","file:///tmp/agent","https://broken.example","http://10.0.0.2:8000"]}"#
            case "offline": status = 404
            case "malformed": body = "not-json"
            case "wrong-types": body = #"{"endpoints":[null,3,{},"garbage"]}"#
            case "lookup-timeout":
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
            case "all-fail": body = #"{"endpoints":["https://broken.example"]}"#
            default: body = #"{"endpoints":[]}"#
            }
        } else {
            switch url.host {
            case "direct.example", "public.example": body = "{\"address\":\"\(discoveryAddress)\"}"
            case "localhost" where scenario == "local": body = "{\"address\":\"\(discoveryAddress)\"}"
            case "localhost": body = #"{"address":"0xwrong"}"#
            case "172.20.1.2":
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
            case "10.0.0.2": body = "not-json"
            default: status = 500
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func discoveryTestSession(_ scenario: String) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [DiscoveryStub.self]
    config.httpAdditionalHeaders = ["X-Case": scenario]
    return URLSession(configuration: config)
}

func discoveryTestRequests(_ scenario: String) -> [URLRequest] {
    DiscoveryStub.requests.matching(scenario)
}

private func relayURL() throws -> URL { try #require(URL(string: "wss://relay.example")) }

@Test func relayLookupDiscoversVerifiedDirectEndpoint() async throws {
    let session = discoveryTestSession("success")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(), session: session, timeout: 1.25)
    let endpoint = try await discovery.resolve(address: discoveryAddress)
    #expect(endpoint.route == .direct)
    #expect(endpoint.webSocketURL.absoluteString == "wss://direct.example/ws")
    let requests = DiscoveryStub.requests.matching("success")
    #expect(requests.map { $0.url!.absoluteString } == [
        "https://relay.example/api/agents/\(discoveryAddress)", "https://direct.example/info"
    ])
    #expect(requests.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData && $0.timeoutInterval == 1.25 })
}

@Test func localProbeCanAvoidRelayLookup() async throws {
    let session = discoveryTestSession("local")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(),
        localEndpoints: [#require(URL(string: "http://localhost:8000"))], session: session)
    #expect(try await discovery.resolve(address: discoveryAddress).route == .direct)
    #expect(DiscoveryStub.requests.matching("local").map { $0.url!.path } == ["/info"])
}

@Test func candidatesRequireIdentityAndContinueAfterFailures() async throws {
    let session = discoveryTestSession("candidates")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(), session: session)
    let endpoint = try await discovery.resolve(address: discoveryAddress)
    #expect(endpoint.baseURL.host == "public.example")
    // Loopback first, then LAN in advertised order, then public. Duplicate,
    // non-HTTP and invalid candidates are not probed.
    #expect(DiscoveryStub.requests.matching("candidates").compactMap { $0.url?.host } == [
        "relay.example", "localhost", "172.20.1.2", "10.0.0.2", "public.example"
    ])
}

@Test(arguments: ["offline", "malformed", "wrong-types", "lookup-timeout", "all-fail", "empty"])
func unavailableDiscoveryFallsBackToRelay(scenario: String) async throws {
    let session = discoveryTestSession(scenario)
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(), session: session)
    let endpoint = try await discovery.resolve(address: discoveryAddress)
    #expect(endpoint.route == .relay)
    #expect(endpoint.webSocketURL.absoluteString == "wss://relay.example/ws/input")
}

@Test func relayNormalizationPreservesBasePathAndSecurity() async throws {
    for suffix in ["/ws", "/ws/announce/", "/ws/input", "/ws/lookup/"] {
        let resolver = try AgentEndpointDiscovery(relayURL: #require(URL(string: "ws://relay.example/base\(suffix)")))
        #expect(resolver.relay.httpURL.absoluteString == "http://relay.example/base")
        #expect(resolver.relay.webSocketURL.absoluteString == "ws://relay.example/base/ws/input")
    }
    #expect(throws: CommunicationError.invalidEndpoint) {
        try AgentEndpointDiscovery(relayURL: #require(URL(string: "https://relay.example?token=x")))
    }
}

@Test func parsedHostsDetermineProximity() throws {
    let samples: [(String, Int)] = [
        ("http://127.0.0.2", 0), ("http://[::1]", 0), ("http://localhost", 0),
        ("http://172.31.255.1", 1), ("http://192.168.0.1", 1), ("http://10.1.2.3", 1),
        ("http://[fd12::1]", 1), ("http://[fe80::1]", 1),
        ("http://172.32.0.1", 2), ("http://localhost.example", 2),
        ("https://example.com:8010", 2), ("https://10.example.com", 2),
    ]
    for (url, priority) in samples {
        #expect(AgentEndpointDiscovery.priority(try #require(URL(string: url))) == priority)
    }
}

@Test func cancellingDiscoveryDoesNotReturnRelayFallback() async throws {
    let session = discoveryTestSession("cancel")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(), session: session)
    let attempt = Task { try await discovery.resolve(address: discoveryAddress) }
    // Wait for the stub's suspended URL request, with a bounded test deadline.
    for _ in 0..<100 where DiscoveryStub.requests.matching("cancel").isEmpty {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(!DiscoveryStub.requests.matching("cancel").isEmpty)
    attempt.cancel()
    await #expect(throws: CancellationError.self) { try await attempt.value }
}

@Test func invalidAgentAddressIsRejectedBeforeNetworking() async throws {
    let session = discoveryTestSession("invalid")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(session: session)
    await #expect(throws: AgentSessionError.invalidAddress) { try await discovery.resolve(address: "hello") }
    #expect(DiscoveryStub.requests.matching("invalid").isEmpty)
}

@Test func totalLookupDeadlineFallsBackWithoutHanging() async throws {
    let session = discoveryTestSession("deadline")
    defer { session.invalidateAndCancel() }
    let discovery = try AgentEndpointDiscovery(relayURL: relayURL(), session: session, timeout: 0.02)
    #expect(try await discovery.resolve(address: discoveryAddress).route == .relay)
}
