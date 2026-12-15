import Foundation

/// One past conversation with an agent, as listed by Session Sync.
public struct SessionSummary: Codable, Sendable, Equatable, Identifiable {
    public enum Activity: String, Codable, Sendable {
        case idle, running, waiting
    }

    /// The session ID to send with CONNECT to resume this conversation.
    public let id: String
    public let title: String
    public let preview: String
    public let activity: Activity
    public let updatedAt: Date?

    public init(id: String, title: String, preview: String = "",
                activity: Activity = .idle, updatedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.preview = preview
        self.activity = activity
        self.updatedAt = updatedAt
    }

    /// Reads one entry of `sessions` in SESSION_SYNC_RESULT or SESSION_CHANGED.
    public init?(json: JSONValue) {
        guard let fields = json.objectValue,
              let id = fields["session_id"]?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        title = fields["title"]?.stringValue ?? ""
        preview = fields["preview"]?.stringValue ?? ""
        activity = fields["activity"]?.stringValue.flatMap(Activity.init(rawValue:)) ?? .idle
        updatedAt = fields["updated_at"]?.stringValue.flatMap(Self.date(from:))
    }

    /// The Host sends ISO 8601 times, with or without fractional seconds.
    static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// The sessions in one SESSION_SYNC_RESULT (all pages) or SESSION_CHANGED frame.
public struct SessionSyncPage: Sendable, Equatable {
    public var sessions: [SessionSummary]
    public var removedIDs: [String]
    /// Pass back to fetch only what changed since this page.
    public var cursor: String?
    /// True when this is the full list rather than the changes since a cursor.
    public var isSnapshot: Bool

    public init(sessions: [SessionSummary] = [], removedIDs: [String] = [],
                cursor: String? = nil, isSnapshot: Bool) {
        self.sessions = sessions
        self.removedIDs = removedIDs
        self.cursor = cursor
        self.isSnapshot = isSnapshot
    }

    public init?(frame: AgentFrame, isSnapshot: Bool = false) {
        guard ["SESSION_SYNC_RESULT", "SESSION_CHANGED"].contains(frame.type) else { return nil }
        if case .array(let items) = frame.fields["sessions"] {
            sessions = items.compactMap(SessionSummary.init(json:))
        } else { sessions = [] }
        if case .array(let items) = frame.fields["removed_session_ids"] {
            removedIDs = items.compactMap(\.stringValue)
        } else { removedIDs = [] }
        cursor = frame.fields["cursor"]?.stringValue
        self.isSnapshot = isSnapshot
    }
}

/// The chat history list, newest first. Apply each page as it arrives.
public struct SessionIndex: Codable, Sendable, Equatable {
    public private(set) var sessions: [SessionSummary]
    public private(set) var cursor: String?

    public init(sessions: [SessionSummary] = [], cursor: String? = nil) {
        self.sessions = sessions
        self.cursor = cursor
    }

    public mutating func apply(_ page: SessionSyncPage) {
        var byID: [String: SessionSummary] = [:]
        if !page.isSnapshot {
            byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        }
        for session in page.sessions { byID[session.id] = session }
        for id in page.removedIDs { byID[id] = nil }
        sessions = byID.values.sorted {
            let first = $0.updatedAt ?? .distantPast, second = $1.updatedAt ?? .distantPast
            return first == second ? $0.id < $1.id : first > second
        }
        if let cursor = page.cursor { self.cursor = cursor }
    }
}

/// A user or agent message from a past session, read from a SESSION_SNAPSHOT record.
/// Tool calls and other events in the transcript are skipped.
public struct TranscriptMessage: Sendable, Equatable {
    public let isUser: Bool
    public let text: String

    public init(isUser: Bool, text: String) {
        self.isUser = isUser
        self.text = text
    }

    public init?(record: JSONValue) {
        guard let data = record.objectValue?["data"]?.objectValue,
              let text = data["content"]?.stringValue, !text.isEmpty else { return nil }
        switch data["type"]?.stringValue {
        case "user": isUser = true
        case "agent": isUser = false
        default: return nil
        }
        self.text = text
    }
}
