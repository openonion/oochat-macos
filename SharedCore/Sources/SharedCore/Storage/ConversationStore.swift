import Foundation

/// One chat message as saved on disk.
public struct StoredMessage: Codable, Equatable, Sendable {
    public let id: UUID
    public let isUser: Bool
    public let text: String
    public let failed: Bool

    public init(id: UUID = UUID(), isUser: Bool, text: String, failed: Bool = false) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.failed = failed
    }
}

/// What the app needs to pick a chat back up after a restart.
public struct StoredConversation: Codable, Equatable, Sendable {
    /// Sent with CONNECT so the agent resumes the same session.
    public var sessionID: String?
    public var messages: [StoredMessage]
    /// The last chat history list, so it can be shown before reconnecting.
    public var history: SessionIndex?
    public var hiddenSessionIDs: Set<String>?
    public var deletedSessionIDs: Set<String>?

    public init(sessionID: String? = nil, messages: [StoredMessage] = [],
                history: SessionIndex? = nil, hiddenSessionIDs: Set<String>? = nil,
                deletedSessionIDs: Set<String>? = nil) {
        self.sessionID = sessionID
        self.messages = messages
        self.history = history
        self.hiddenSessionIDs = hiddenSessionIDs
        self.deletedSessionIDs = deletedSessionIDs
    }

    public mutating func deleteSessionLocally(_ id: String) {
        deletedSessionIDs = (deletedSessionIDs ?? []).union([id])
        removeLocallyDeletedSessions()
    }

    public mutating func removeLocallyDeletedSessions() {
        let deleted = deletedSessionIDs ?? []
        guard !deleted.isEmpty else { return }
        hiddenSessionIDs = hiddenSessionIDs?.subtracting(deleted)
        if let history {
            self.history = SessionIndex(sessions: history.sessions.filter { !deleted.contains($0.id) },
                                        cursor: history.cursor)
        }
        if let sessionID, deleted.contains(sessionID) {
            self.sessionID = nil
            messages = []
        }
    }
}

/// Saves one conversation per agent as a JSON file.
public struct ConversationStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/<appFolder>/Conversations`
    public static func standard(appFolder: String) -> ConversationStore {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appending(path: appFolder).appending(path: "Conversations")
        return ConversationStore(directory: folder)
    }

    /// Returns an empty conversation if nothing was saved or the file is unreadable.
    public func load(agentID: UUID) -> StoredConversation {
        guard let data = try? Data(contentsOf: fileURL(for: agentID)),
              var saved = try? JSONDecoder().decode(StoredConversation.self, from: data)
        else { return StoredConversation() }
        saved.removeLocallyDeletedSessions()
        return saved
    }

    public func save(_ conversation: StoredConversation, agentID: UUID) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        var saved = conversation
        saved.removeLocallyDeletedSessions()
        let data = try JSONEncoder().encode(saved)
        try data.write(to: fileURL(for: agentID), options: .atomic)
    }

    public func delete(agentID: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: agentID))
    }

    private func fileURL(for agentID: UUID) -> URL {
        directory.appending(path: "\(agentID.uuidString).json")
    }
}
