import Foundation
import Testing
@testable import SharedCore

private func session(_ id: String, minutesAgo: Double) -> SessionSummary {
    SessionSummary(id: id, title: id, updatedAt: Date(timeIntervalSinceNow: -minutesAgo * 60))
}

struct SessionIndexTests {
    @Test func snapshotReplacesListNewestFirst() {
        var index = SessionIndex(sessions: [session("gone", minutesAgo: 1)])
        index.apply(SessionSyncPage(sessions: [session("old", minutesAgo: 30),
                                               session("new", minutesAgo: 2)],
                                    cursor: "c1", isSnapshot: true))
        #expect(index.sessions.map(\.id) == ["new", "old"])
        #expect(index.cursor == "c1")
    }

    @Test func changesUpdateAndRemoveSessions() {
        var index = SessionIndex()
        index.apply(SessionSyncPage(sessions: [session("a", minutesAgo: 10),
                                               session("b", minutesAgo: 20)],
                                    cursor: "c1", isSnapshot: true))
        index.apply(SessionSyncPage(sessions: [session("b", minutesAgo: 0)],
                                    removedIDs: ["a"], cursor: "c2", isSnapshot: false))
        #expect(index.sessions.map(\.id) == ["b"])
        #expect(index.cursor == "c2")
    }

    @Test func pageWithoutCursorKeepsPreviousCursor() {
        var index = SessionIndex(cursor: "keep")
        index.apply(SessionSyncPage(isSnapshot: false))
        #expect(index.cursor == "keep")
    }

    @Test func summaryReadsHostFields() throws {
        let json: JSONValue = .object([
            "session_id": .string("s1"), "title": .string("Fix the build"),
            "preview": .string("Done"), "activity": .string("waiting"),
            "updated_at": .string("2026-10-21T10:00:00Z"),
        ])
        let summary = try #require(SessionSummary(json: json))
        #expect(summary.title == "Fix the build")
        #expect(summary.activity == .waiting)
        #expect(summary.updatedAt == Date(timeIntervalSince1970: 1_792_576_800))
    }

    @Test func summaryWithoutIDIsSkipped() {
        #expect(SessionSummary(json: .object(["title": .string("x")])) == nil)
    }

    @Test func unknownActivityCountsAsIdle() throws {
        let json: JSONValue = .object(["session_id": .string("s"), "activity": .string("new")])
        #expect(try #require(SessionSummary(json: json)).activity == .idle)
    }

    @Test func indexSurvivesSaveAndLoad() throws {
        let index = SessionIndex(sessions: [session("a", minutesAgo: 1)], cursor: "c")
        let data = try JSONEncoder().encode(index)
        #expect(try JSONDecoder().decode(SessionIndex.self, from: data) == index)
    }
}

struct TranscriptMessageTests {
    @Test func readsUserAndAgentRecords() throws {
        let user: JSONValue = .object(["data": .object(["type": .string("user"),
                                                        "content": .string("hi")])])
        let agent: JSONValue = .object(["data": .object(["type": .string("agent"),
                                                         "content": .string("hello")])])
        #expect(TranscriptMessage(record: user) == TranscriptMessage(isUser: true, text: "hi"))
        #expect(TranscriptMessage(record: agent) == TranscriptMessage(isUser: false, text: "hello"))
    }

    @Test func skipsEventsAndEmptyMessages() {
        let tool: JSONValue = .object(["data": .object(["type": .string("tool_call"),
                                                        "content": .string("bash")])])
        let empty: JSONValue = .object(["data": .object(["type": .string("agent"),
                                                         "content": .string("")])])
        #expect(TranscriptMessage(record: tool) == nil)
        #expect(TranscriptMessage(record: empty) == nil)
    }
}
