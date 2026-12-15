import Foundation

public struct AgentEndpoint: Sendable, Equatable {
    public enum Route: Sendable { case direct, relay }
    public let baseURL: URL
    public let route: Route

    /// Pass the server base URL, not a `/ws` or `/info` URL.
    public init(baseURL: URL, route: Route) throws {
        guard let scheme = baseURL.scheme?.lowercased(),
              ["http", "https", "ws", "wss"].contains(scheme),
              let host = baseURL.host, !host.isEmpty,
              baseURL.user == nil, baseURL.password == nil,
              baseURL.query == nil, baseURL.fragment == nil else {
            throw CommunicationError.invalidEndpoint
        }
        self.baseURL = baseURL
        self.route = route
    }

    public var infoURL: URL { httpURL.appendingPathComponent("info") }
    public var webSocketURL: URL {
        convertedURL(webSocket: true).appendingPathComponent(route == .direct ? "ws" : "ws/input")
    }
    public var lookupURL: URL { convertedURL(webSocket: true).appendingPathComponent("ws/lookup") }
    public var httpURL: URL { convertedURL(webSocket: false) }

    private func convertedURL(webSocket: Bool) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let secure = ["https", "wss"].contains(components.scheme?.lowercased() ?? "")
        components.scheme = webSocket ? (secure ? "wss" : "ws") : (secure ? "https" : "http")
        return components.url!
    }
}
