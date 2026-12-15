import Foundation

/// Native counterpart of connectonion-react's connect/endpoint.ts resolver.
/// A successful /info probe confirms the advertised address, not authentication;
/// the selected endpoint must still complete the signed CONNECT handshake.
public struct AgentEndpointDiscovery: Sendable {
    public static let defaultRelayURL = URL(string: "wss://oo.openonion.ai")!
    public let relay: AgentEndpoint
    private let localEndpoints: [URL]
    private let session: URLSession
    private let timeout: TimeInterval

    /// Local candidates are opt-in: localhost on an iPhone means that iPhone,
    /// not the developer's Mac. Both local and published candidates use /info.
    public init(relayURL: URL = Self.defaultRelayURL, localEndpoints: [URL] = [],
                session: URLSession = .shared, timeout: TimeInterval = 3) throws {
        guard timeout.isFinite, timeout > 0 else { throw CommunicationError.invalidEndpoint }
        relay = try AgentEndpoint(baseURL: Self.normalizedRelay(relayURL), route: .relay)
        self.localEndpoints = localEndpoints
        self.session = session
        self.timeout = timeout
    }

    /// Resolve anew for each connection attempt; unreachable/stale records must
    /// never prevent relay fallback. Caller cancellation is never swallowed.
    public func resolve(address: String) async throws -> AgentEndpoint {
        guard AgentAddress.isValid(address) else { throw AgentSessionError.invalidAddress }
        try Task.checkCancellation()
        var visited = Set<URL>()
        for url in Self.prioritized(localEndpoints) {
            if let endpoint = try await probe(url, address: address, visited: &visited) { return endpoint }
        }

        let lookup = relay.httpURL.appendingPathComponent("api/agents").appendingPathComponent(address)
        let record = try await fetchObject(lookup)
        let published: [URL]
        if case .array(let values) = record?["endpoints"] {
            published = values.compactMap { $0.stringValue.flatMap(URL.init(string:)) }
        } else { published = [] }
        for url in Self.prioritized(published) {
            if let endpoint = try await probe(url, address: address, visited: &visited) { return endpoint }
        }
        try Task.checkCancellation()
        return relay
    }

    private func probe(_ url: URL, address: String, visited: inout Set<URL>) async throws -> AgentEndpoint? {
        try Task.checkCancellation()
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let endpoint = try? AgentEndpoint(baseURL: url, route: .direct),
              visited.insert(endpoint.infoURL).inserted else { return nil }
        guard let info = try await fetchObject(endpoint.infoURL),
              info["address"]?.stringValue == address else { return nil }
        return endpoint
    }

    private func fetchObject(_ url: URL) async throws -> [String: JSONValue]? {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let probeRequest = request
        do {
            // URLRequest.timeoutInterval is an inactivity timeout. Add a total
            // deadline to match React's AbortSignal.timeout even for slow bodies.
            let value = try await withThrowingTaskGroup(of: JSONValue.self) { group in
                group.addTask { try await HTTPClient(session: session).send(probeRequest) }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let value = try await group.next() else { throw CancellationError() }
                return value
            }
            try Task.checkCancellation()
            return value.objectValue
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private static func normalizedRelay(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/ws/announce", "/ws/input", "/ws/lookup", "/ws"] {
            if path.hasSuffix(suffix) { path.removeLast(suffix.count); break }
        }
        parts.path = path
        return parts.url ?? url
    }

    private static func prioritized(_ urls: [URL]) -> [URL] {
        urls.enumerated().sorted {
            let left = priority($0.element), right = priority($1.element)
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    /// Classify the parsed host, avoiding substring matches in ports/domains.
    static func priority(_ url: URL) -> Int {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return 2 }
        if host == "localhost" || host == "::1" { return 0 }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        if pieces.count == 4 {
            let octets = pieces.compactMap { UInt8($0) }
            if octets.count == 4 {
                if octets[0] == 127 { return 0 }
                if octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
                    || (octets[0] == 192 && octets[1] == 168)
                    || (octets[0] == 169 && octets[1] == 254) { return 1 }
            }
        }
        if host.contains(":"), ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains(where: host.hasPrefix) { return 1 }
        return 2
    }
}

enum AgentAddress {
    static func isValid(_ address: String) -> Bool {
        address.range(of: #"^0x[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil
    }
}
