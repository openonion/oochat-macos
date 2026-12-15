import Foundation
import Testing
@testable import SharedCore

/// A store in a fresh temporary folder, so tests never touch real app data.
private func makeStore() -> ConversationStore {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "ConversationStoreTests-\(UUID().uuidString)")
    return ConversationStore(directory: folder)
}

private let sample = StoredConversation(
    sessionID: "session-1",
    messages: [
        StoredMessage(isUser: true, text: "hello"),
        StoredMessage(isUser: false, text: "hi there"),
        StoredMessage(isUser: true, text: "are you there?", failed: true),
    ]
)

struct ConversationStoreTests {
    @Test func savedConversationLoadsBack() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(sample, agentID: agent)
        #expect(store.load(agentID: agent) == sample)
    }

    @Test func nothingSavedLoadsEmpty() {
        let loaded = makeStore().load(agentID: UUID())
        #expect(loaded.sessionID == nil)
        #expect(loaded.messages.isEmpty)
    }

    @Test func savingAgainReplacesOldConversation() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(sample, agentID: agent)
        let newer = StoredConversation(sessionID: "session-2", messages: [])
        try store.save(newer, agentID: agent)
        #expect(store.load(agentID: agent) == newer)
    }

    @Test func agentsKeepSeparateConversations() throws {
        let store = makeStore()
        let first = UUID(), second = UUID()
        try store.save(sample, agentID: first)
        #expect(store.load(agentID: second).messages.isEmpty)
        #expect(store.load(agentID: first) == sample)
    }

    @Test func deleteRemovesConversation() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(sample, agentID: agent)
        store.delete(agentID: agent)
        #expect(store.load(agentID: agent).messages.isEmpty)
    }

    @Test func corruptFileLoadsEmpty() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(sample, agentID: agent)
        let file = store.directory.appending(path: "\(agent.uuidString).json")
        try Data("not json".utf8).write(to: file)
        #expect(store.load(agentID: agent) == StoredConversation())
    }

    @Test func messageIDsSurviveRoundTrip() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(sample, agentID: agent)
        let ids = store.load(agentID: agent).messages.map(\.id)
        #expect(ids == sample.messages.map(\.id))
    }
}

struct ConversationHistoryStoreTests {
    @Test func historyListIsSavedWithConversation() throws {
        let store = makeStore()
        let agent = UUID()
        let history = SessionIndex(sessions: [SessionSummary(id: "s1", title: "Hello")],
                                   cursor: "c1")
        try store.save(StoredConversation(sessionID: "s1", history: history), agentID: agent)
        #expect(store.load(agentID: agent).history == history)
    }

    @Test func filesSavedBeforeHistoryStillLoad() throws {
        let store = makeStore()
        let agent = UUID()
        try store.save(StoredConversation(), agentID: agent)
        let file = store.directory.appending(path: "\(agent.uuidString).json")
        try Data(#"{"sessionID":"old","messages":[]}"#.utf8).write(to: file)
        let loaded = store.load(agentID: agent)
        #expect(loaded.sessionID == "old")
        #expect(loaded.history == nil)
    }
}

struct LocalChatDeletionTests {
    @Test func deletingCurrentChatClearsMessagesAndHiddenEntryAfterReload() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let agent = UUID()
        var saved = StoredConversation(sessionID: "s1", messages: sample.messages,
                                       history: SessionIndex(sessions: [SessionSummary(id: "s1", title: "Private")], cursor: "c1"),
                                       hiddenSessionIDs: ["s1"])
        saved.deleteSessionLocally("s1")
        try store.save(saved, agentID: agent)
        let loaded = ConversationStore(directory: store.directory).load(agentID: agent)
        #expect(loaded.sessionID == nil)
        #expect(loaded.messages.isEmpty)
        #expect(loaded.history?.sessions.isEmpty == true)
        #expect(loaded.history?.cursor == "c1")
        #expect(loaded.hiddenSessionIDs == [])
        #expect(loaded.deletedSessionIDs == ["s1"])
    }

    @Test func deletingAnotherChatPreservesCurrentMessagesAndOtherAgents() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let agent = UUID(), other = UUID()
        try store.save(sample, agentID: other)
        var saved = StoredConversation(sessionID: "s2", messages: sample.messages,
                                       history: SessionIndex(sessions: [SessionSummary(id: "s1", title: "Delete"), SessionSummary(id: "s2", title: "Keep")]),
                                       hiddenSessionIDs: ["s1", "s2"])
        saved.deleteSessionLocally("s1")
        try store.save(saved, agentID: agent)
        let loaded = store.load(agentID: agent)
        #expect(loaded.sessionID == "s2")
        #expect(loaded.messages == sample.messages)
        #expect(loaded.history?.sessions.map(\.id) == ["s2"])
        #expect(loaded.hiddenSessionIDs == ["s2"])
        #expect(store.load(agentID: other) == sample)
    }

    @Test func serverSnapshotAndDeltaCannotRestoreDeletedChatInCache() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let agent = UUID()
        for snapshot in [true, false] {
            var saved = StoredConversation(history: SessionIndex(), deletedSessionIDs: ["s1"])
            saved.history?.apply(SessionSyncPage(sessions: [SessionSummary(id: "s1", title: "Deleted"), SessionSummary(id: "s2", title: "Keep")], cursor: "new", isSnapshot: snapshot))
            try store.save(saved, agentID: agent)
            let loaded = store.load(agentID: agent)
            #expect(loaded.history?.sessions.map(\.id) == ["s2"])
            #expect(loaded.deletedSessionIDs == ["s1"])
            #expect(loaded.history?.cursor == "new")
        }
    }

    @Test func preDeletionFilesLoadWithoutDeletedIDs() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let agent = UUID()
        try store.save(sample, agentID: agent)
        let file = store.directory.appending(path: "\(agent.uuidString).json")
        try Data(#"{"sessionID":"old","messages":[],"hiddenSessionIDs":["hidden"]}"#.utf8).write(to: file)
        let loaded = store.load(agentID: agent)
        #expect(loaded.sessionID == "old")
        #expect(loaded.hiddenSessionIDs == ["hidden"])
        #expect(loaded.deletedSessionIDs == nil)
    }
}
