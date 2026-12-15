import Foundation

public protocol WebSocketConnection: Sendable {
    func resume()
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
}

extension URLSessionWebSocketTask: WebSocketConnection {}

/// One socket per client. A receive loop belongs to the session layer above this actor.
public actor WebSocketClient {
    public typealias Factory = @Sendable (URL) -> any WebSocketConnection
    private let factory: Factory
    private var connection: (any WebSocketConnection)?
    private var generation = UUID()
    private var receiving = false

    public init(session: URLSession = .shared) {
        factory = { session.webSocketTask(with: $0) }
    }

    public init(factory: @escaping Factory) { self.factory = factory }

    /// Starts the handshake. A successful send/receive confirms the connection.
    public func connect(to url: URL) throws {
        guard ["ws", "wss"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else {
            throw CommunicationError.invalidEndpoint
        }
        disconnect()
        let socket = factory(url)
        connection = socket
        socket.resume()
    }

    public func disconnect() {
        connection?.cancel(with: .normalClosure, reason: nil)
        connection = nil
        generation = UUID()
        receiving = false
    }

    public func send<Message: Encodable & Sendable>(_ message: Message) async throws {
        guard let socket = connection else { throw CommunicationError.notConnected }
        let current = generation
        let data = try JSONEncoder().encode(message)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
            try Task.checkCancellation()
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
        guard current == generation else { throw CommunicationError.connectionChanged }
    }

    public func receive<Message: Decodable & Sendable>(as type: Message.Type = Message.self) async throws -> Message {
        guard let socket = connection else { throw CommunicationError.notConnected }
        guard !receiving else { throw CommunicationError.receiveAlreadyInProgress }
        let current = generation
        receiving = true
        defer { if current == generation { receiving = false } }
        let message = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result = try await socket.receive()
            try Task.checkCancellation()
            return result
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
        guard current == generation else { throw CommunicationError.connectionChanged }
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw CommunicationError.unsupportedMessage
        }
        return try JSONDecoder().decode(type, from: data)
    }

    deinit { connection?.cancel(with: .goingAway, reason: nil) }
}
