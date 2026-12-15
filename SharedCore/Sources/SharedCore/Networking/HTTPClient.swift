import Foundation

/// URLSession can be supplied by the caller for configuration or deterministic tests.
public struct HTTPClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func get<Response: Decodable & Sendable>(
        _ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 30
    ) async throws -> Response {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await send(request)
    }

    public func post<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        _ url: URL, body: Body, headers: [String: String] = [:], timeout: TimeInterval = 30
    ) async throws -> Response {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    public func send<Response: Decodable & Sendable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CommunicationError.invalidHTTPResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CommunicationError.httpStatus(http.statusCode, body: data)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}
