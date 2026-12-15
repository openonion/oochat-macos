import Foundation

public enum AgentSessionError: Error, Sendable, Equatable {
    case invalidAddress
    case busy
    case disconnected
    case timeout
    case invalidFrame
    case unsupportedProtocol
    case server(message: String, code: String?)
    case keychain(Int32)
}

public struct AgentFrame: Sendable, Equatable, Codable {
    public let fields: [String: JSONValue]
    public var type: String { fields["type"]?.stringValue ?? "" }
    public init(fields: [String: JSONValue]) throws {
        guard let type = fields["type"]?.stringValue, !type.isEmpty else {
            throw AgentSessionError.invalidFrame
        }
        self.fields = fields
    }
    public init(from decoder: any Decoder) throws {
        try self.init(fields: decoder.singleValueContainer().decode([String: JSONValue].self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }
}

public struct AgentFile: Sendable, Equatable {
    public let name: String
    /// A data URL, matching the React SDK's file.dataUrl wire representation.
    public let dataURL: String
    public init(name: String, dataURL: String) { self.name = name; self.dataURL = dataURL }
}

public struct AgentResult: Sendable, Equatable {
    public let text: String
    public let frame: AgentFrame
}

extension JSONValue {
    public var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    public var objectValue: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
}

/// Only sign the SDK's known authentication fields. No generic Double-based
/// canonicalization is used for signatures.
enum AgentAuthentication {
    struct ConnectPayload: Encodable {
        let extensions: [String: [String]] = ["session-sync": ["0.1"]]
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct SessionSyncPayload: Encodable {
        let type = "SESSION_SYNC"
        let request_id: String
        let cursor: String?
        let page_token: String?
        let limit: Int
        let include_archived = false
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct SessionWatchPayload: Encodable {
        let type = "SESSION_WATCH"
        let request_id: String
        let cursor: String
        let include_archived = false
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct SessionGetPayload: Encodable {
        let type = "SESSION_GET"
        let request_id: String
        let session_id: String
        let page_token: String?
        let limit: Int
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct ProviderCommandPayload: Encodable {
        let type: String
        let invocationId: String
        let requestId: String
        let stateRevision: Int
        let text: String?
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct ProviderApprovalPayload: Encodable {
        let type = "APPROVAL_RESPONSE"
        let request_id: String
        let approved: Bool
        let scope: String
        let mode: String?
        let nonce: String
        let timestamp: Int64
        let to: String
    }
    struct OnboardPayload: Encodable {
        let invite_code: String
        let timestamp: Int64
    }
    static let descriptor: JSONValue = .object([
        "name": .string("oip"), "version": .string("0.1"),
        "min_version": .string("0.1"), "max_version": .string("0.1"),
    ])

    static func envelope<T: Encodable>(payload: T, signer: any AgentSigner) throws -> [String: JSONValue] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(payload)
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
        return ["payload": .object(fields), "from": .string(signer.address),
                "signature": .string(try signer.sign(bytes)), "timestamp": fields["timestamp"]!]
    }

    /// A signed command: the Host verifies `payload` and runs that, so the
    /// unsigned top-level copy of its fields is only for older readers.
    static func command<T: Encodable>(_ payload: T, signer: any AgentSigner) throws -> [String: JSONValue] {
        var frame = try envelope(payload: payload, signer: signer)
        for (key, value) in frame["payload"]?.objectValue ?? [:] where key != "to" { frame[key] = value }
        return frame
    }

    static func connect(signer: any AgentSigner, address: String, route: AgentEndpoint.Route,
                        sessionID: String?, timestamp: Int64, nonce: String) throws -> [String: JSONValue] {
        var frame = try envelope(payload: ConnectPayload(nonce: nonce, timestamp: timestamp, to: address), signer: signer)
        frame["type"] = .string("CONNECT")
        frame["protocol"] = descriptor
        if route == .relay { frame["to"] = .string(address) }
        if let sessionID { frame["session_id"] = .string(sessionID) }
        return frame
    }

    static func supports(_ descriptor: JSONValue?) -> Bool {
        guard let descriptor, descriptor != .null else { return true }
        return descriptor.objectValue?["name"] == .string("oip")
            && descriptor.objectValue?["version"] == .string("0.1")
    }
}
